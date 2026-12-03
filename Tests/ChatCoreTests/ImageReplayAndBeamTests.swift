import Foundation
import Testing
@testable import ChatCore

private func okResponse(_ reply: String = "OK") -> OpenRouterHTTPResponse {
    OpenRouterHTTPResponse(statusCode: 200, lines: AsyncThrowingStream { continuation in
        continuation.yield(#"data: {"choices":[{"delta":{"content":"\#(reply)"}}]}"#)
        continuation.yield("data: [DONE]")
        continuation.finish()
    })
}

private final class RequestBodyRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [[String: Any]] = []

    func record(_ request: URLRequest) {
        guard let data = request.httpBody,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        lock.lock()
        bodies.append(obj)
        lock.unlock()
    }

    func snapshot() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }
}

private func makeAttachment(id: String, byteSize: Int, mediaType: String = "image/png") -> ImageAttachment {
    ImageAttachment(id: id, mediaType: mediaType, width: 64, height: 64, byteSize: byteSize)
}

@Test func openRouterReplaysAtMostThreeMostRecentEarlierImagesAndMarksOlderOmitted() async throws {
    let payload1 = Data(repeating: 0x11, count: 128)
    let payload2 = Data(repeating: 0x22, count: 128)
    let payload3 = Data(repeating: 0x33, count: 128)
    let payload4 = Data(repeating: 0x44, count: 128)
    let blobs: [String: Data] = [
        "img-1": payload1,
        "img-2": payload2,
        "img-3": payload3,
        "img-4": payload4,
    ]

    let messages: [ChatMessage] = [
        ChatMessage(id: "u1", role: "user", text: "First image", attachments: [makeAttachment(id: "img-1", byteSize: payload1.count)]),
        ChatMessage(id: "a1", role: "assistant", text: "Got 1"),
        ChatMessage(id: "u2", role: "user", text: "Second image", attachments: [makeAttachment(id: "img-2", byteSize: payload2.count)]),
        ChatMessage(id: "a2", role: "assistant", text: "Got 2"),
        ChatMessage(id: "u3", role: "user", text: "", attachments: [makeAttachment(id: "img-3", byteSize: payload3.count)]),
        ChatMessage(id: "a3", role: "assistant", text: "Got 3"),
        ChatMessage(id: "u4", role: "user", text: "Fourth image", attachments: [makeAttachment(id: "img-4", byteSize: payload4.count)]),
        ChatMessage(id: "a4", role: "assistant", text: "Got 4"),
        ChatMessage(id: "u5", role: "user", text: "Compare the recent ones"),
    ]

    let recorder = RequestBodyRecorder()
    let fetch: OpenRouterFetch = { request in
        recorder.record(request)
        return okResponse()
    }

    _ = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "openai/gpt-4.1-mini",
        instructions: "Test",
        messages: messages,
        onDelta: { _ in },
        onSearching: {},
        fetch: fetch,
        attachmentDataLoader: { blobs[$0.id] }
    ))

    let bodies = recorder.snapshot()
    #expect(bodies.count == 1)
    let sent = try #require(bodies[0]["messages"] as? [[String: Any]])
    // Index 0 is system, then u1 (1), a1 (2), u2 (3), a2 (4), u3 (5), a3 (6), u4 (7), a4 (8), u5 (9)
    #expect(sent.count == 10)

    // u1 (oldest, 4th earlier image) -> text + [Earlier image omitted]
    let u1Parts = try #require(sent[1]["content"] as? [[String: Any]])
    #expect(u1Parts.count == 2)
    #expect(u1Parts[0]["type"] as? String == "text")
    #expect(u1Parts[0]["text"] as? String == "First image")
    #expect(u1Parts[1]["type"] as? String == "text")
    #expect(u1Parts[1]["text"] as? String == "[Earlier image omitted]")

    // u2 (3rd most recent earlier image) -> text + image_url
    let u2Parts = try #require(sent[3]["content"] as? [[String: Any]])
    #expect(u2Parts.count == 2)
    #expect(u2Parts[1]["type"] as? String == "image_url")
    #expect((u2Parts[1]["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64,\(payload2.base64EncodedString())")

    // u3 (2nd most recent earlier image, image-only) -> [image_url]
    let u3Parts = try #require(sent[5]["content"] as? [[String: Any]])
    #expect(u3Parts.count == 1)
    #expect(u3Parts[0]["type"] as? String == "image_url")
    #expect((u3Parts[0]["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64,\(payload3.base64EncodedString())")

    // u4 (most recent earlier image) -> text + image_url
    let u4Parts = try #require(sent[7]["content"] as? [[String: Any]])
    #expect(u4Parts.count == 2)
    #expect(u4Parts[1]["type"] as? String == "image_url")
    #expect((u4Parts[1]["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64,\(payload4.base64EncodedString())")

    // u5 (current turn, text-only) -> plain string
    #expect(sent[9]["content"] as? String == "Compare the recent ones")
}

@Test func openRouterEnforcesTenMegabyteReplayBudgetWhileAlwaysKeepingCurrentTurnImages() async throws {
    let fourMB = 4 * 1024 * 1024
    let oneMB = 1 * 1024 * 1024
    let threeMB = 3 * 1024 * 1024

    // Case 1: Current turn has 4 MB (always kept, leaves 6 MB for earlier turns).
    // Earlier turns: u3 = 4 MB (fits -> 8 MB total), u2 = 4 MB (would be 12 MB -> omitted), u1 = 1 MB (older -> omitted).
    let blobs1: [String: Data] = [
        "old-1mb": Data(repeating: 0x01, count: oneMB),
        "mid-4mb": Data(repeating: 0x02, count: fourMB),
        "recent-4mb": Data(repeating: 0x03, count: fourMB),
        "cur-4mb": Data(repeating: 0x04, count: fourMB),
    ]
    let messages1: [ChatMessage] = [
        ChatMessage(id: "u1", role: "user", text: "Old small", attachments: [makeAttachment(id: "old-1mb", byteSize: oneMB)]),
        ChatMessage(id: "a1", role: "assistant", text: "A1"),
        ChatMessage(id: "u2", role: "user", text: "Mid large", attachments: [makeAttachment(id: "mid-4mb", byteSize: fourMB)]),
        ChatMessage(id: "a2", role: "assistant", text: "A2"),
        ChatMessage(id: "u3", role: "user", text: "Recent large", attachments: [makeAttachment(id: "recent-4mb", byteSize: fourMB)]),
        ChatMessage(id: "a3", role: "assistant", text: "A3"),
        ChatMessage(id: "u4", role: "user", text: "Current", attachments: [makeAttachment(id: "cur-4mb", byteSize: fourMB)]),
    ]

    let recorder1 = RequestBodyRecorder()
    _ = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "openai/gpt-4.1-mini",
        instructions: "Test",
        messages: messages1,
        onDelta: { _ in },
        onSearching: {},
        fetch: { request in
            recorder1.record(request)
            return okResponse()
        },
        attachmentDataLoader: { blobs1[$0.id] }
    ))

    let sent1 = try #require(recorder1.snapshot().first?["messages"] as? [[String: Any]])
    let u1Parts = try #require(sent1[1]["content"] as? [[String: Any]])
    #expect(u1Parts[1]["text"] as? String == "[Earlier image omitted]")
    let u2Parts = try #require(sent1[3]["content"] as? [[String: Any]])
    #expect(u2Parts[1]["text"] as? String == "[Earlier image omitted]")
    let u3Parts = try #require(sent1[5]["content"] as? [[String: Any]])
    #expect(u3Parts[1]["type"] as? String == "image_url")
    let u4Parts = try #require(sent1[7]["content"] as? [[String: Any]])
    #expect(u4Parts[1]["type"] as? String == "image_url")

    // Case 2: Current turn has 5 images totaling 15 MB (> 10 MB budget) -> all 5 current images are preserved,
    // while earlier image is omitted.
    var blobs2: [String: Data] = ["earlier": Data(repeating: 0x0A, count: 1024)]
    var currentAttachments: [ImageAttachment] = []
    for i in 1...5 {
        let id = "cur-\(i)"
        blobs2[id] = Data(repeating: UInt8(i), count: threeMB)
        currentAttachments.append(makeAttachment(id: id, byteSize: threeMB))
    }
    let messages2: [ChatMessage] = [
        ChatMessage(id: "u1", role: "user", text: "Earlier", attachments: [makeAttachment(id: "earlier", byteSize: 1024)]),
        ChatMessage(id: "a1", role: "assistant", text: "A1"),
        ChatMessage(id: "u2", role: "user", text: "Five current", attachments: currentAttachments),
    ]

    let immutableBlobs2 = blobs2
    let recorder2 = RequestBodyRecorder()
    _ = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "openai/gpt-4.1-mini",
        instructions: "Test",
        messages: messages2,
        onDelta: { _ in },
        onSearching: {},
        fetch: { request in
            recorder2.record(request)
            return okResponse()
        },
        attachmentDataLoader: { immutableBlobs2[$0.id] }
    ))

    let sent2 = try #require(recorder2.snapshot().first?["messages"] as? [[String: Any]])
    let earlierParts = try #require(sent2[1]["content"] as? [[String: Any]])
    #expect(earlierParts[1]["text"] as? String == "[Earlier image omitted]")
    let currentParts = try #require(sent2[3]["content"] as? [[String: Any]])
    let currentImageParts = currentParts.filter { $0["type"] as? String == "image_url" }
    #expect(currentImageParts.count == 5)
}

@Test func openRouterReplacesMissingEarlierAttachmentWithUnavailableMarkerWithoutFailing() async throws {
    let readable = Data(repeating: 0x55, count: 64)
    let blobs: [String: Data] = ["img-ok": readable]

    let messages: [ChatMessage] = [
        ChatMessage(id: "u1", role: "user", text: "Readable", attachments: [makeAttachment(id: "img-ok", byteSize: readable.count)]),
        ChatMessage(id: "a1", role: "assistant", text: "A1"),
        ChatMessage(id: "u2", role: "user", text: "Missing file", attachments: [makeAttachment(id: "img-missing", byteSize: 64)]),
        ChatMessage(id: "a2", role: "assistant", text: "A2"),
        ChatMessage(id: "u3", role: "user", text: "Follow up"),
    ]

    let recorder = RequestBodyRecorder()
    let reply = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "openai/gpt-4.1-mini",
        instructions: "Test",
        messages: messages,
        onDelta: { _ in },
        onSearching: {},
        fetch: { request in
            recorder.record(request)
            return okResponse("Still works")
        },
        attachmentDataLoader: { blobs[$0.id] }
    ))

    #expect(reply == "Still works")
    let sent = try #require(recorder.snapshot().first?["messages"] as? [[String: Any]])
    let u1Parts = try #require(sent[1]["content"] as? [[String: Any]])
    #expect(u1Parts[1]["type"] as? String == "image_url")
    let u2Parts = try #require(sent[3]["content"] as? [[String: Any]])
    #expect(u2Parts[1]["type"] as? String == "text")
    #expect(u2Parts[1]["text"] as? String == "[Image unavailable]")
}

@Test func chatClientReplaysPersistedRecentImagesAfterRelaunchAndHistoryReopen() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-replay-history-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let stateURL = root.appendingPathComponent("state.json")
    let configURL = root.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test-key",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )

    let recorder = RequestBodyRecorder()
    let fetch: OpenRouterFetch = { request in
        recorder.record(request)
        return okResponse("Noted")
    }

    func sendAndAwait(_ client: ChatClient, _ text: String, attachments: [DraftImageAttachment] = [], id: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            client.onDone = { continuation.resume() }
            client.onError = { continuation.resume(throwing: $0) }
            Task {
                do {
                    try await client.send(text, attachments: attachments, userMessageId: id)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    let options = ChatClientOptions(
        openRouterFetch: fetch,
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: ["SPEEDCHAT_STATE_DIR": root.path]
    )

    // Session 1: send 4 turns each with a persisted image attachment
    let client1 = ChatClient(options: options)
    _ = try await client1.connect()
    let drafts = (1...4).map { i in
        DraftImageAttachment(
            id: "att-\(i)",
            mediaType: "image/png",
            width: 32,
            height: 32,
            data: Data(repeating: UInt8(i), count: 96)
        )
    }
    for (idx, draft) in drafts.enumerated() {
        try await sendAndAwait(client1, "Turn \(idx + 1)", attachments: [draft], id: "u-\(idx + 1)")
    }
    let cid = try #require(client1.conversationId)
    await client1.close()

    // Session 2 (relaunch): reconnects to saved conversation, switches to New Chat, then reopens from History
    let client2 = ChatClient(options: options)
    let resumed = try await client2.connect()
    #expect(resumed.conversationId == cid)
    _ = try await client2.newChat()
    let reopened = try client2.openConversation(id: cid)
    #expect(reopened.conversationId == cid)

    // Delete att-4's file from disk to verify missing-file fallback after reopen too
    let att4URL = try #require(StateStore.attachmentURL(conversationId: cid, attachment: drafts[3].metadata, stateURL: stateURL))
    try FileManager.default.removeItem(at: att4URL)

    // Follow-up turn after History reopen:
    // att-4 is missing -> [Image unavailable] (does not consume the 3-image replay cap)
    // att-3, att-2, att-1 -> all 3 readable earlier images replayed as image_url!
    try await sendAndAwait(client2, "Follow-up after reopen", id: "u-5")

    // Also test with a 5th readable image persisted, then follow-up:
    let draft5 = DraftImageAttachment(id: "att-5", mediaType: "image/png", width: 32, height: 32, data: Data(repeating: 0x05, count: 96))
    try await sendAndAwait(client2, "Turn 6", attachments: [draft5], id: "u-6")
    try await sendAndAwait(client2, "Final follow-up", id: "u-7")
    await client2.close()

    let allBodies = recorder.snapshot()
    // 4 initial turns + u-5 + u-6 + u-7 = 7 requests
    #expect(allBodies.count == 7)

    // Check u-5 (index 4): att-1, att-2, att-3 replayed; att-4 unavailable
    let u5Messages = try #require(allBodies[4]["messages"] as? [[String: Any]])
    #expect((u5Messages[1]["content"] as? [[String: Any]])?[1]["type"] as? String == "image_url")
    #expect((u5Messages[3]["content"] as? [[String: Any]])?[1]["type"] as? String == "image_url")
    #expect((u5Messages[5]["content"] as? [[String: Any]])?[1]["type"] as? String == "image_url")
    #expect((u5Messages[7]["content"] as? [[String: Any]])?[1]["text"] as? String == "[Image unavailable]")

    // Check u-7 (index 6): att-5, att-3, att-2 replayed (3 most recent readable); att-4 unavailable; att-1 omitted!
    let u7Messages = try #require(allBodies[6]["messages"] as? [[String: Any]])
    #expect((u7Messages[1]["content"] as? [[String: Any]])?[1]["text"] as? String == "[Earlier image omitted]")
    #expect((u7Messages[3]["content"] as? [[String: Any]])?[1]["type"] as? String == "image_url")
    #expect((u7Messages[5]["content"] as? [[String: Any]])?[1]["type"] as? String == "image_url")
    #expect((u7Messages[7]["content"] as? [[String: Any]])?[1]["text"] as? String == "[Image unavailable]")
    #expect((u7Messages[11]["content"] as? [[String: Any]])?[1]["type"] as? String == "image_url")
}

@Test func beamQuotedContextFoldingMarksEarlierImageMessagesAndPreservesPostFoldImages() async throws {
    let postFoldPayload = Data(repeating: 0x77, count: 64)
    let blobs: [String: Data] = [
        "old-single": Data(repeating: 0x11, count: 64),
        "old-multi-1": Data(repeating: 0x22, count: 64),
        "old-multi-2": Data(repeating: 0x33, count: 64),
        "current-img": postFoldPayload,
    ]

    let messages: [ChatMessage] = [
        ChatMessage(
            id: "u1",
            role: "user",
            text: "Check this layout",
            attachments: [makeAttachment(id: "old-single", byteSize: 64)]
        ),
        ChatMessage(id: "a1", role: "assistant", text: "Looks misaligned"),
        ChatMessage(
            id: "u2",
            role: "user",
            text: "",
            attachments: [
                makeAttachment(id: "old-multi-1", byteSize: 64),
                makeAttachment(id: "old-multi-2", byteSize: 64),
            ]
        ),
        ChatMessage(id: "a2", role: "assistant", text: "Both screenshots show the same bug"),
        ChatMessage(
            id: "u3",
            role: "user",
            text: "How about this fix?",
            attachments: [makeAttachment(id: "current-img", byteSize: postFoldPayload.count)]
        ),
    ]

    let recorder = RequestBodyRecorder()
    _ = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "reflection/beam-1.0-501b-a23b",
        instructions: "Test",
        messages: messages,
        onDelta: { _ in },
        onSearching: {},
        fetch: { request in
            recorder.record(request)
            return okResponse("Fixed!")
        },
        attachmentDataLoader: { blobs[$0.id] }
    ))

    let sent = try #require(recorder.snapshot().first?["messages"] as? [[String: Any]])
    // System + folded u3 (with quoted history prepended and current-img still attached)
    #expect(sent.count == 2)
    let userParts = try #require(sent[1]["content"] as? [[String: Any]])
    #expect(userParts.count == 2)

    let textPart = try #require(userParts[0]["text"] as? String)
    #expect(textPart.contains("User: Check this layout [1 image attached]"))
    #expect(textPart.contains("User: [2 images attached]"))
    #expect(textPart.contains("Assistant: Looks misaligned"))
    #expect(textPart.contains("Assistant: Both screenshots show the same bug"))
    #expect(textPart.hasSuffix("How about this fix?"))

    #expect(userParts[1]["type"] as? String == "image_url")
    #expect((userParts[1]["image_url"] as? [String: Any])?["url"] as? String == "data:image/png;base64,\(postFoldPayload.base64EncodedString())")
}
