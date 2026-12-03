import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import ChatCore
@testable import SpeedChat

private func makeTestPNG(width: Int = 40, height: Int = 30, transparent: Bool = false) throws -> Data {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
    for y in 0..<height {
        for x in 0..<width {
            let offset = y * bytesPerRow + x * 4
            let a: UInt8 = (transparent && x < 10 && y < 10) ? 0 : 255
            pixels[offset] = a == 0 ? 0 : 30
            pixels[offset + 1] = a == 0 ? 0 : 140
            pixels[offset + 2] = a == 0 ? 0 : 220
            pixels[offset + 3] = a
        }
    }
    let ctx = try #require(CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let data = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    #expect(CGImageDestinationFinalize(dest))
    return data as Data
}

@Test @MainActor func chatStoreStagesRemovableImagesPreservesPerConversationDraftsAndSendsImageOnlyTurn() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-store-img-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let img1URL = dir.appendingPathComponent("shot1.png")
    let img2URL = dir.appendingPathComponent("shot2.png")
    let badURL = dir.appendingPathComponent("notes.txt")
    try makeTestPNG(transparent: true).write(to: img1URL)
    try makeTestPNG(transparent: false).write(to: img2URL)
    try Data("hello".utf8).write(to: badURL)

    let backend = RecordingHistoryBackend()
    let store = ChatStore(makeBridge: { backend })
    store.connect()
    try await waitForHistoryCondition { backend.startedOptions != nil }

    let models = [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")]
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: [ChatMessage(id: "m1", role: "user", text: "Conversation A")],
        models: models,
        model: "openai/gpt-4.1-mini"
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-a" && store.session.canSend }

    // Pick mixed batch via injectable hook: 2 valid + 1 unsupported
    store.pickImageFiles = { [img1URL, badURL, img2URL] }
    store.attachImagesFromFilePicker()
    #expect(store.draftAttachments.count == 2)
    #expect(store.attachmentNotice?.contains("unsupported") == true)
    #expect(store.canSendDraft)

    // Remove second staged image
    let secondId = store.draftAttachments[1].id
    store.removeDraftAttachment(id: secondId)
    #expect(store.draftAttachments.count == 1)
    let keptAttachment = store.draftAttachments[0]

    // Hide & show panel preserves staged draft images
    store.hide()
    store.show()
    #expect(store.draftAttachments == [keptAttachment])

    // Switch to conv-b, verify draft is empty there, stage a draft there, then switch back to conv-a
    store.openHistoryConversation(id: "conv-b")
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-b",
        messages: [ChatMessage(id: "m2", role: "user", text: "Conversation B")],
        models: models,
        model: "openai/gpt-4.1-mini"
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-b" }
    #expect(store.draftAttachments.isEmpty)
    store.draft = "Draft in B"

    store.openHistoryConversation(id: "conv-a")
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: [ChatMessage(id: "m1", role: "user", text: "Conversation A")],
        models: models,
        model: "openai/gpt-4.1-mini"
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-a" }
    #expect(store.draft.isEmpty)
    #expect(store.draftAttachments == [keptAttachment])

    // Send image-only message (no text)
    store.send()
    #expect(store.draftAttachments.isEmpty)
    #expect(store.session.messages.last?.text == "")
    #expect(store.session.messages.last?.attachments == [keptAttachment.metadata])
    #expect(store.loadAttachmentData(for: keptAttachment.metadata) == keptAttachment.data)

    let sentCommand = backend.commands.last
    guard case let .send(text, attachments, _, _) = sentCommand else {
        Issue.record("Expected .send command with attachments, got \(String(describing: sentCommand))")
        return
    }
    #expect(text.isEmpty)
    #expect(attachments == [keptAttachment])

    // Complete turn, stage another image, then New Chat clears staged images
    backend.emit(BridgeEvent(type: "done", conversationId: "conv-a", executionID: store.session.executionID))
    try await waitForHistoryCondition { store.session.canInteract }

    store.attachImageFiles([img1URL])
    #expect(store.draftAttachments.count == 1)
    store.newChat()
    #expect(store.draftAttachments.isEmpty)
}

@Test @MainActor func bridgeProcessPersistsAndSendsMultimodalImageTurnEndToEnd() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-bridge-img-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test-key",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )
    let imgURL = dir.appendingPathComponent("diagram.png")
    try makeTestPNG(width: 48, height: 36, transparent: false).write(to: imgURL)

    final class RequestCapture: @unchecked Sendable {
        let lock = NSLock()
        var body: [String: Any]?
        func set(_ data: Data) {
            let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            lock.lock(); body = parsed; lock.unlock()
        }
        func get() -> [String: Any]? {
            lock.lock(); defer { lock.unlock() }; return body
        }
    }
    let capture = RequestCapture()
    let fetch: OpenRouterFetch = { request in
        if let body = request.httpBody { capture.set(body) }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            continuation.yield(#"data: {"choices":[{"delta":{"content":"I see your diagram."}}]}"#)
            continuation.yield("data: [DONE]")
            continuation.finish()
        }
        return OpenRouterHTTPResponse(statusCode: 200, lines: stream)
    }

    let bridge = BridgeProcess()
    let store = ChatStore()
    store.fixtureMode = true
    store.stateURL = stateURL

    let (events, sink) = AsyncStream<BridgeEvent>.makeStream()
    bridge.start(
        options: ChatClientOptions(
            openRouterFetch: fetch,
            openRouterConfigURL: configURL,
            stateURL: stateURL
        ),
        onEvent: { sink.yield($0) }
    )
    let forward = Task { @MainActor in
        for await event in events {
            store.receive(event)
        }
    }
    defer {
        forward.cancel()
        sink.finish()
        bridge.close()
    }

    try await waitForHistoryCondition { store.session.canSend }

    store.draft = "Describe this diagram"
    store.attachImageFiles([imgURL])
    #expect(store.draftAttachments.count == 1)
    let staged = store.draftAttachments[0]
    store.send()

    let sendCmd = try #require(store.fixtureCommands.last)
    bridge.send(sendCmd)

    try await waitForHistoryCondition {
        store.session.canInteract && store.session.messages.contains(where: { $0.role == "assistant" && $0.text.contains("I see your diagram.") })
    }

    let payload = try #require(capture.get())
    let messages = try #require(payload["messages"] as? [[String: Any]])
    let userMsg = try #require(messages.last)
    let parts = try #require(userMsg["content"] as? [[String: Any]])
    #expect(parts.count == 2)
    #expect(parts[0]["type"] as? String == "text")
    #expect(parts[0]["text"] as? String == "Describe this diagram")
    #expect(parts[1]["type"] as? String == "image_url")
    let imageURL = try #require((parts[1]["image_url"] as? [String: Any])?["url"] as? String)
    #expect(imageURL.hasPrefix("data:image/jpeg;base64,"))

    let cid = try #require(store.session.conversationId)
    let diskBytes = StateStore.loadAttachmentData(conversationId: cid, attachment: staged.metadata, stateURL: stateURL)
    #expect(diskBytes == staged.data)
}

