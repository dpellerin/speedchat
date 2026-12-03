import AppKit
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

@Test @MainActor func bridgeAndStoreRetryVisionUnsupportedImageOnlyTurnInPlaceAcrossModelSwitch() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-bridge-retry-img-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    let models = [
        ChatModel(model: "deepseek/deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash"),
        ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini"),
    ]
    try OpenRouterClient.saveConfig(key: "sk-or-test-key", models: models, to: configURL)
    let imgURL = dir.appendingPathComponent("ui-bug.png")
    try makeTestPNG(width: 44, height: 32, transparent: false).write(to: imgURL)

    final class RequestLog: @unchecked Sendable {
        let lock = NSLock()
        var payloads = [[String: Any]]()
        func append(_ data: Data) {
            if let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                lock.withLock { payloads.append(parsed) }
            }
        }
        func all() -> [[String: Any]] { lock.withLock { payloads } }
    }
    let log = RequestLog()
    let fetch: OpenRouterFetch = { request in
        let body = try #require(request.httpBody)
        log.append(body)
        let parsed = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let model = try #require(parsed["model"] as? String)
        if model == "deepseek/deepseek-v4.1-flash" {
            return OpenRouterHTTPResponse(
                statusCode: 422,
                lines: AsyncThrowingStream { $0.finish() },
                errorBody: #"{"error":{"message":"No endpoints found that support image input","code":422}}"#
            )
        }
        return OpenRouterHTTPResponse(
            statusCode: 200,
            lines: AsyncThrowingStream { continuation in
                continuation.yield(#"data: {"choices":[{"delta":{"content":"Got it."}}]}"#)
                continuation.yield("data: [DONE]")
                continuation.finish()
            }
        )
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
            stateURL: stateURL,
            env: [:]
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

    // Image-only send on non-vision model
    store.attachImageFiles([imgURL])
    let staged = try #require(store.draftAttachments.first)
    store.send()
    let userMsgId = try #require(store.session.messages.last?.id)
    bridge.send(try #require(store.fixtureCommands.last))

    try await waitForHistoryCondition { store.session.failed && store.session.canInteract }
    #expect(store.session.canRetry)
    #expect(store.session.notice.localizedCaseInsensitiveContains("vision-capable"))
    #expect(store.session.notice.localizedCaseInsensitiveContains("retry"))
    #expect(log.all().count == 1)
    let cid = try #require(store.session.conversationId)
    #expect(StateStore.loadAttachmentData(conversationId: cid, attachment: staged.metadata, stateURL: stateURL, env: [:]) == staged.data)

    // Switch to vision-capable model and click Retry
    store.selectModel("openai/gpt-4.1-mini")
    bridge.send(try #require(store.fixtureCommands.last))
    try await waitForHistoryCondition { store.session.selectedModel == "openai/gpt-4.1-mini" && store.session.canInteract }
    #expect(store.session.canRetry)

    store.retry()
    let retryExecutionID = try #require(store.session.executionID)
    let retryCmd = try #require(store.fixtureCommands.last)
    #expect(retryCmd == .retry(itemId: userMsgId, executionID: retryExecutionID))
    bridge.send(retryCmd)

    try await waitForHistoryCondition {
        store.session.canInteract && store.session.messages.contains(where: { $0.role == "assistant" && $0.text == "Got it." })
    }

    #expect(!store.session.canRetry)
    #expect(store.session.messages.count == 2)
    #expect(store.session.messages[0].id == userMsgId)
    #expect(store.session.messages[0].text.isEmpty)
    #expect(store.session.messages[0].attachments == [staged.metadata])

    let allPayloads = log.all()
    #expect(allPayloads.count == 2)
    #expect(allPayloads[1]["model"] as? String == "openai/gpt-4.1-mini")
    let retryMessages = try #require(allPayloads[1]["messages"] as? [[String: Any]])
    let retryUserMessages = retryMessages.filter { ($0["role"] as? String) == "user" }
    #expect(retryUserMessages.count == 1)
    let parts = try #require(retryUserMessages[0]["content"] as? [[String: Any]])
    #expect(parts.count == 1)
    #expect(parts[0]["type"] as? String == "image_url")

    let saved = try #require(StateStore.load(from: stateURL))
    #expect(saved.messages == store.session.messages)
}

@Test @MainActor func bridgeAndStoreStopDuringImageTurnPreservesSubmittedMessageAndPersistedAttachments() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-bridge-stop-img-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test-key",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )
    let imgURL = dir.appendingPathComponent("screen.png")
    try makeTestPNG(width: 40, height: 30, transparent: false).write(to: imgURL)

    let (replyStream, replySink) = AsyncThrowingStream<String, Error>.makeStream()
    let fetch: OpenRouterFetch = { _ in
        OpenRouterHTTPResponse(statusCode: 200, lines: replyStream)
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
            stateURL: stateURL,
            env: [:]
        ),
        onEvent: { sink.yield($0) }
    )
    let forward = Task { @MainActor in
        for await event in events {
            store.receive(event)
        }
    }
    defer {
        replySink.finish()
        forward.cancel()
        sink.finish()
        bridge.close()
    }

    try await waitForHistoryCondition { store.session.canSend }

    store.draft = "Check this UI"
    store.attachImageFiles([imgURL])
    let staged = try #require(store.draftAttachments.first)
    store.send()
    let userMsgId = try #require(store.session.messages.last?.id)
    bridge.send(try #require(store.fixtureCommands.last))

    replySink.yield(#"data: {"choices":[{"delta":{"content":"Analyzing…"}}]}"#)
    try await waitForHistoryCondition {
        store.session.messages.contains(where: { $0.role == "assistant" && $0.text == "Analyzing…" })
    }

    store.interrupt()
    bridge.send(try #require(store.fixtureCommands.last))
    try await waitForHistoryCondition { store.session.canSend }

    #expect(!store.session.canRetry)
    #expect(store.session.messages.count == 2)
    #expect(store.session.messages[0].id == userMsgId)
    #expect(store.session.messages[0].text == "Check this UI")
    #expect(store.session.messages[0].attachments == [staged.metadata])
    #expect(store.session.messages[1].text == "Analyzing…")

    let cid = try #require(store.session.conversationId)
    #expect(StateStore.loadAttachmentData(conversationId: cid, attachment: staged.metadata, stateURL: stateURL, env: [:]) == staged.data)
    let saved = try #require(StateStore.load(from: stateURL))
    #expect(saved.messages == store.session.messages)
}

@Test @MainActor func chatStoreOpensAndDismissesLightboxForDraftAndTranscriptAttachments() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-lightbox-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stateURL = dir.appendingPathComponent("state.json")
    let img1URL = dir.appendingPathComponent("draft.png")
    let img2URL = dir.appendingPathComponent("saved.png")
    try makeTestPNG(width: 44, height: 32, transparent: true).write(to: img1URL)
    try makeTestPNG(width: 60, height: 40, transparent: false).write(to: img2URL)

    let normalizedSaved = try ImageAttachmentNormalizer.normalize(fileURL: img2URL, id: "saved-att")
    let savedMeta = try StateStore.saveAttachment(normalizedSaved, conversationId: "conv-lb", stateURL: stateURL)
    let missingMeta = ImageAttachment(id: "missing-att", mediaType: "image/png", width: 32, height: 32, byteSize: 64)

    let store = ChatStore()
    store.fixtureMode = true
    store.stateURL = stateURL
    store.receive(BridgeEvent(
        type: "ready",
        conversationId: "conv-lb",
        messages: [
            ChatMessage(id: "u1", role: "user", text: "Check these", attachments: [savedMeta, missingMeta])
        ],
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        model: "openai/gpt-4.1-mini"
    ))

    // Open lightbox from composer draft attachment
    store.attachImageFiles([img1URL])
    let staged = try #require(store.draftAttachments.first)
    store.openLightbox(draftAttachment: staged)
    #expect(store.lightboxImage == staged)

    // Dismissing lightbox clears it and refocuses composer
    let focusBeforeDismiss = store.focusToken
    store.dismissLightbox()
    #expect(store.lightboxImage == nil)
    #expect(store.focusToken == focusBeforeDismiss + 1)

    // Removing the viewed draft attachment clears lightbox
    store.openLightbox(draftAttachment: staged)
    store.removeDraftAttachment(id: staged.id)
    #expect(store.lightboxImage == nil)

    // Missing transcript attachment does not open lightbox
    #expect(!store.openLightbox(attachment: missingMeta))
    #expect(store.lightboxImage == nil)

    // Persisted transcript attachment opens lightbox with disk bytes
    #expect(store.openLightbox(attachment: savedMeta))
    #expect(store.lightboxImage == LightboxImage(
        id: savedMeta.id,
        mediaType: savedMeta.mediaType,
        width: savedMeta.width,
        height: savedMeta.height,
        data: normalizedSaved.data
    ))

    // Hiding panel clears lightbox
    store.hide()
    #expect(store.lightboxImage == nil)

    // Opening history clears lightbox
    #expect(store.openLightbox(attachment: savedMeta))
    store.openHistory()
    #expect(store.lightboxImage == nil)
    store.closeHistory()

    // New chat clears lightbox
    #expect(store.openLightbox(attachment: savedMeta))
    store.newChat()
    #expect(store.lightboxImage == nil)
}

@Test @MainActor func copyMessageCopiesTextWhenPresentAndFirstImageForImageOnlyUserMessages() throws {
    @MainActor final class RecordingPasteboard: PasteboardTarget {
        var string: String?
        var pngData: Data?
        var tiffData: Data?
        func writeString(_ text: String) -> Bool {
            string = text
            pngData = nil
            tiffData = nil
            return true
        }
        func writeImage(pngData: Data?, tiffData: Data?) -> Bool {
            guard pngData != nil || tiffData != nil else { return false }
            string = nil
            self.pngData = pngData
            self.tiffData = tiffData
            return true
        }
    }

    let pasteboard = RecordingPasteboard()

    let firstData = try makeTestPNG(width: 48, height: 32, transparent: true)
    let secondNormalized = try ImageAttachmentNormalizer.normalize(data: try makeTestPNG(width: 80, height: 60, transparent: false), id: "att-2")
    let firstAtt = ImageAttachment(id: "att-1", mediaType: "image/png", width: 48, height: 32, byteSize: firstData.count)
    let secondAtt = secondNormalized.metadata
    let missingAtt = ImageAttachment(id: "att-missing", mediaType: "image/png", width: 20, height: 20, byteSize: 64)

    let loader: (ImageAttachment) -> Data? = { att in
        switch att.id {
        case "att-1": return firstData
        case "att-2": return secondNormalized.data
        default: return nil
        }
    }

    // 1. User message with text AND image still copies text
    let textAndImage = ChatMessage(id: "u1", role: "user", text: "Caption with screenshot", attachments: [firstAtt])
    #expect(NativeActions.copyMessage(textAndImage, loadAttachmentData: loader, to: pasteboard))
    #expect(pasteboard.string == "Caption with screenshot")
    #expect(pasteboard.pngData == nil)

    // 2. Image-only user message copies the first image to pasteboard
    let imageOnly = ChatMessage(id: "u2", role: "user", text: "", attachments: [firstAtt, secondAtt])
    #expect(NativeActions.copyMessage(imageOnly, loadAttachmentData: loader, to: pasteboard))
    #expect(pasteboard.string == nil)
    let copiedPNG = try #require(pasteboard.pngData)
    let copiedRep = try #require(NSBitmapImageRep(data: copiedPNG))
    #expect(copiedRep.pixelsWide == 48)
    #expect(copiedRep.pixelsHigh == 32)
    #expect(pasteboard.tiffData != nil)

    // 3. Image-only user message with missing first image falls back to next available image (JPEG -> PNG + TIFF)
    let missingFirst = ChatMessage(id: "u3", role: "user", text: "   ", attachments: [missingAtt, secondAtt])
    #expect(NativeActions.copyMessage(missingFirst, loadAttachmentData: loader, to: pasteboard))
    let fallbackPNG = try #require(pasteboard.pngData)
    let fallbackRep = try #require(NSBitmapImageRep(data: fallbackPNG))
    #expect(fallbackRep.pixelsWide == 80)
    #expect(fallbackRep.pixelsHigh == 60)
    #expect(pasteboard.tiffData != nil)

    // 4. Image-only user message with all missing attachments returns false without wiping pasteboard
    NativeActions.copy("keep me", to: pasteboard)
    let allMissing = ChatMessage(id: "u4", role: "user", text: "", attachments: [missingAtt])
    #expect(!NativeActions.copyMessage(allMissing, loadAttachmentData: loader, to: pasteboard))
    #expect(pasteboard.string == "keep me")
}

@Test @MainActor func bridgeAcceptSendFailureDoesNotLeaveCanRetryEnabled() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("speedchat-acceptsend-fail-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test-key",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )
    let imgURL = dir.appendingPathComponent("blocked.png")
    try makeTestPNG(width: 32, height: 32, transparent: false).write(to: imgURL)

    // Block attachment persistence by placing a regular file where the attachments directory belongs
    let attachmentsBlocker = StateStore.attachmentsDirectory(stateURL: stateURL)
    try Data("not-a-directory".utf8).write(to: attachmentsBlocker)

    let fetch: OpenRouterFetch = { _ in
        Issue.record("Provider should not be called when acceptSend fails")
        throw CancellationError()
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
            stateURL: stateURL,
            env: [:]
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

    store.draft = "Should fail to persist attachment"
    store.attachImageFiles([imgURL])
    store.send()
    bridge.send(try #require(store.fixtureCommands.last))

    try await waitForHistoryCondition { store.session.failed && store.session.canInteract }
    #expect(!store.session.canRetry)
    #expect(store.session.failedUserMessageId == nil)
    #expect(store.session.messages.isEmpty)
}

