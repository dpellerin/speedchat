import Foundation
import Testing
@testable import ChatCore

private func cachingSSEStream(_ payloads: [[String: Any]]) -> OpenRouterHTTPResponse {
    OpenRouterHTTPResponse(statusCode: 200, lines: AsyncThrowingStream { continuation in
        for payload in payloads {
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let json = String(data: data, encoding: .utf8) {
                continuation.yield("data: \(json)")
            }
        }
        continuation.yield("data: [DONE]")
        continuation.finish()
    })
}

private final class CapturedRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies = [[String: Any]]()

    func append(_ body: [String: Any]) {
        lock.withLock { bodies.append(body) }
    }

    func snapshot() -> [[String: Any]] {
        lock.withLock { bodies }
    }
}

@Test func openRouterRequestsIncludeTopLevelCacheControlForConversationCaching() async throws {
    let captured = CapturedRequests()
    let fetch: OpenRouterFetch = { request in
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        captured.append(body)
        return cachingSSEStream([["choices": [["delta": ["content": "Cached reply"]]]]])
    }

    let reply = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "anthropic/claude-sonnet-4.5",
        instructions: "System prompt",
        messages: [
            ChatMessage(id: "u1", role: "user", text: "First question"),
            ChatMessage(id: "a1", role: "assistant", text: "First answer"),
            ChatMessage(id: "u2", role: "user", text: "Follow-up"),
        ],
        onDelta: { _ in },
        onSearching: {},
        fetch: fetch
    ))

    #expect(reply == "Cached reply")
    let requests = captured.snapshot()
    #expect(requests.count == 1)
    let cacheControl = try #require(requests[0]["cache_control"] as? [String: String])
    #expect(cacheControl == ["type": "ephemeral"])
    let messages = try #require(requests[0]["messages"] as? [[String: Any]])
    #expect(messages[0]["content"] as? String == "System prompt")
    #expect(messages[1]["content"] as? String == "First question")
    #expect(messages[2]["content"] as? String == "First answer")
    #expect(messages[3]["content"] as? String == "Follow-up")
}

@Test func openRouterWebSearchPassTwoPreservesSystemPromptAndMultimodalPrefix() async throws {
    let captured = CapturedRequests()
    let attachment = ImageAttachment(id: "img-1", mediaType: "image/png", width: 64, height: 64, byteSize: 8)
    let imageData = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02, 0x03, 0x04])

    let fetch: OpenRouterFetch = { request in
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        captured.append(body)
        if captured.snapshot().count == 1 {
            return cachingSSEStream([[
                "choices": [[
                    "delta": [
                        "tool_calls": [[
                            "index": 0,
                            "id": "call_1",
                            "function": [
                                "name": "web_search",
                                "arguments": #"{"query":"latest swift release"}"#,
                            ],
                        ]],
                    ],
                ]],
            ]])
        }
        return cachingSSEStream([[
            "choices": [[
                "delta": ["content": "Swift 6.2 is current."],
            ]],
        ]])
    }

    let reply = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "anthropic/claude-sonnet-4.5",
        instructions: "Base system instructions.",
        messages: [
            ChatMessage(id: "u1", role: "user", text: "Earlier context"),
            ChatMessage(id: "a1", role: "assistant", text: "Earlier reply"),
            ChatMessage(id: "u2", role: "user", text: "What version is shown here?", attachments: [attachment]),
        ],
        onDelta: { _ in },
        onSearching: {},
        fetch: fetch,
        attachmentDataLoader: { $0.id == attachment.id ? imageData : nil }
    ))

    #expect(reply == "Swift 6.2 is current.")
    let requests = captured.snapshot()
    #expect(requests.count == 2)

    let pass1Messages = try #require(requests[0]["messages"] as? [[String: Any]])
    let pass2Messages = try #require(requests[1]["messages"] as? [[String: Any]])
    #expect(pass1Messages.count == 4)
    #expect(pass2Messages.count == 4)

    // System prompt (index 0) and all prior messages must remain byte-for-byte identical.
    #expect(pass1Messages[0]["content"] as? String == "Base system instructions.")
    #expect(pass2Messages[0]["content"] as? String == "Base system instructions.")
    #expect(pass1Messages[1]["content"] as? String == "Earlier context")
    #expect(pass2Messages[1]["content"] as? String == "Earlier context")
    #expect(pass1Messages[2]["content"] as? String == "Earlier reply")
    #expect(pass2Messages[2]["content"] as? String == "Earlier reply")

    // On the current multimodal user turn, Pass 2 keeps the existing text + image_url parts first
    // and appends the web-search focus guidance after them.
    let pass1Parts = try #require(pass1Messages[3]["content"] as? [[String: Any]])
    let pass2Parts = try #require(pass2Messages[3]["content"] as? [[String: Any]])
    #expect(pass1Parts.count == 2)
    #expect(pass2Parts.count == 3)
    #expect(pass2Parts[0]["text"] as? String == pass1Parts[0]["text"] as? String)
    #expect((pass2Parts[1]["image_url"] as? [String: String])?["url"] == (pass1Parts[1]["image_url"] as? [String: String])?["url"])
    let trailingGuidance = try #require(pass2Parts[2]["text"] as? String)
    #expect(trailingGuidance.contains("latest swift release"))

    // Pass 2 still includes cache_control and web plugin.
    #expect((requests[1]["cache_control"] as? [String: String]) == ["type": "ephemeral"])
}

@Test func openRouterFallsBackWithoutCacheControlOnCacheControl400() async throws {
    let captured = CapturedRequests()
    let fetch: OpenRouterFetch = { request in
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        captured.append(body)
        if body["cache_control"] != nil {
            return OpenRouterHTTPResponse(
                statusCode: 400,
                lines: AsyncThrowingStream { $0.finish() },
                errorBody: #"{"error":{"message":"Unsupported parameter: cache_control","code":400}}"#
            )
        }
        return cachingSSEStream([["choices": [["delta": ["content": "Fallback succeeded"]]]]])
    }

    let reply = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "example/strict-model",
        instructions: "System prompt",
        messages: [ChatMessage(id: "u1", role: "user", text: "Hello")],
        onDelta: { _ in },
        onSearching: {},
        fetch: fetch
    ))

    #expect(reply == "Fallback succeeded")
    let requests = captured.snapshot()
    #expect(requests.count == 2)
    #expect(requests[0]["cache_control"] != nil)
    #expect(requests[0]["tools"] != nil)
    #expect(requests[1]["cache_control"] == nil)
    // Tools should be preserved when falling back specifically from a cache_control rejection.
    #expect(requests[1]["tools"] != nil)
}
