import Foundation
import Testing
@testable import ChatCore

@Test func stopBeforeOpenRouterDispatchSettlesAndKeepsSubmission() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("or-stop-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let configURL = root.appendingPathComponent("openrouter.json")
    let stateURL = root.appendingPathComponent("state.json")
    try OpenRouterClient.saveConfig(key: "test-key", to: configURL)

    let options = ChatClientOptions(
        openRouterFetch: { _ in
            Issue.record("Stop already won before OpenRouter dispatch")
            return OpenRouterHTTPResponse(statusCode: 200, lines: AsyncThrowingStream { $0.finish() })
        },
        openRouterConfigURL: configURL, stateURL: stateURL, env: [:]
    )
    let client = ChatClient(options: options)
    let ready = try await client.connect()
    let model = try #require(ready.models.first?.model)
    _ = try await client.selectModel(model)

    let submitted = ChatMessage(id: "first-submission", role: "user", text: "Keep this for later.")
    let executionID = UUID()
    try await confirmation("the stopped turn settles once") { done in
        client.onDone = { done() }
        try client.acceptSend(submitted.text, userMessageId: submitted.id, executionID: executionID)
        await client.interrupt()
        await client.interrupt()
        try await client.startSend(executionID: executionID)
        let remainsBusy = client.busy
        #expect(!remainsBusy)
    }
    await client.close()

    let reopened = ChatClient(options: options)
    #expect(try await reopened.connect().messages == [submitted])
    await reopened.close()
}

@Test func stopDuringImageTurnKeepsSubmittedMessageAndPersistedAttachments() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("or-stop-img-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let configURL = root.appendingPathComponent("openrouter.json")
    let stateURL = root.appendingPathComponent("state.json")
    try OpenRouterClient.saveConfig(key: "test-key", to: configURL)

    let imageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x04, 0x05, 0x06])
    let draftAttachment = DraftImageAttachment(
        id: "att-stop-1",
        mediaType: "image/png",
        width: 40,
        height: 30,
        data: imageBytes
    )

    let options = ChatClientOptions(
        openRouterFetch: { _ in
            Issue.record("Stop already won before OpenRouter dispatch")
            return OpenRouterHTTPResponse(statusCode: 200, lines: AsyncThrowingStream { $0.finish() })
        },
        openRouterConfigURL: configURL, stateURL: stateURL, env: [:]
    )
    let client = ChatClient(options: options)
    _ = try await client.connect()

    let executionID = UUID()
    try await confirmation("the stopped image turn settles once") { done in
        client.onDone = { done() }
        try client.acceptSend(
            "Inspect this",
            attachments: [draftAttachment],
            userMessageId: "u-stop-img",
            executionID: executionID
        )
        // Attachment must already be persisted at acceptSend time.
        let cid = try #require(client.conversationId)
        #expect(StateStore.loadAttachmentData(conversationId: cid, attachment: draftAttachment.metadata, stateURL: stateURL, env: [:]) == imageBytes)

        await client.interrupt()
        try await client.startSend(executionID: executionID)
        #expect(!client.busy)
    }
    let cid = try #require(client.conversationId)
    await client.close()

    let reopened = ChatClient(options: options)
    let restored = try await reopened.connect()
    #expect(restored.conversationId == cid)
    #expect(restored.messages == [
        ChatMessage(id: "u-stop-img", role: "user", text: "Inspect this", attachments: [draftAttachment.metadata])
    ])
    #expect(StateStore.loadAttachmentData(conversationId: cid, attachment: draftAttachment.metadata, stateURL: stateURL, env: [:]) == imageBytes)
    await reopened.close()
}
