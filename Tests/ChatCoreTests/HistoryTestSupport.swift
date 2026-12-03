import Foundation
@testable import ChatCore

final class HistoryTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) {
        self.current = start
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }

    func advance(days: Double) {
        advance(by: days * 86_400)
    }
}

func completeHistoryCodexTurn(
    rpc: FakeCodexTransport,
    threadId: String,
    turnId: String = "turn-1",
    userMessageId: String,
    userText: String,
    replyId: String,
    replyText: String
) {
    rpc.onNotification?(CodexNotification(method: "item/started", params: [
        "threadId": threadId, "turnId": turnId,
        "item": [
            "id": "codex-user-\(userMessageId)", "type": "userMessage", "clientId": userMessageId,
            "content": [["type": "text", "text": userText]],
        ],
    ]))
    rpc.onNotification?(CodexNotification(method: "item/completed", params: [
        "threadId": threadId, "turnId": turnId,
        "item": ["id": replyId, "type": "agentMessage", "text": replyText],
    ]))
    rpc.onNotification?(CodexNotification(method: "turn/completed", params: [
        "threadId": threadId, "turn": ["id": turnId, "status": "completed"],
    ]))
}

final class HistoryOpenRouterStub: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String]
    private var holdNext = false
    private var heldContinuation: CheckedContinuation<OpenRouterHTTPResponse, Never>?

    init(replies: [String] = []) {
        self.replies = replies
    }

    func hold() {
        lock.withLock { holdNext = true }
    }

    func release(reply: String) {
        let cont = lock.withLock { () -> CheckedContinuation<OpenRouterHTTPResponse, Never>? in
            holdNext = false
            let pending = heldContinuation
            heldContinuation = nil
            return pending
        }
        cont?.resume(returning: openRouterHistoryReply(reply))
    }

    func fetch(_ request: URLRequest) async throws -> OpenRouterHTTPResponse {
        let shouldHold = lock.withLock { holdNext }
        if shouldHold {
            return await withCheckedContinuation { cont in
                lock.withLock { heldContinuation = cont }
            }
        }
        let text = lock.withLock { replies.isEmpty ? "Reply." : replies.removeFirst() }
        return openRouterHistoryReply(text)
    }
}

func openRouterHistoryReply(_ text: String, reasoning: String? = nil) -> OpenRouterHTTPResponse {
    let lines = AsyncThrowingStream<String, Error> { sink in
        if let reasoning,
           let data = try? JSONSerialization.data(withJSONObject: ["choices": [["delta": ["reasoning": reasoning]]]]),
           let json = String(data: data, encoding: .utf8) {
            sink.yield("data: \(json)")
        }
        if let data = try? JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": text]]]]),
           let json = String(data: data, encoding: .utf8) {
            sink.yield("data: \(json)")
        }
        sink.yield("data: [DONE]")
        sink.finish()
    }
    return OpenRouterHTTPResponse(statusCode: 200, lines: lines)
}

func sendHistoryOpenRouterTurn(
    client: ChatClient,
    text: String,
    userMessageId: String
) async throws {
    let (done, continuation) = AsyncStream<Void>.makeStream()
    let previous = client.onDone
    client.onDone = {
        previous?()
        continuation.yield()
    }
    defer { client.onDone = previous }
    try await client.send(text, userMessageId: userMessageId)
    for await _ in done { break }
}
