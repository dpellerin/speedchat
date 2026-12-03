import Foundation
import Testing
@testable import ChatCore

@Test func openRouterProviderErrorsIncludeNestedReasonAndProvider() {
    let body = #"{"error":{"message":"Provider returned error","code":400,"metadata":{"provider_name":"Example provider","raw":"{\"error\":{\"message\":\"Unsupported request parameter: reasoning_effort\"}}"}}}"#
    let error = OpenRouterClient.extractError(status: 400, bodyText: body)
    #expect(error.status == 400)
    #expect(error.rawBody == body)
    #expect(error.message.contains("Example provider"))
    #expect(error.message.contains("Unsupported request parameter: reasoning_effort"))
    #expect(error.message.contains("400"))
}

@Test func openRouterErrorsAreNotRewrittenAsCodexFailures() {
    let error = OpenRouterClient.extractError(status: 429, bodyText: #"{"error":{"message":"Rate limit exceeded"}}"#)
    #expect(StateStore.friendlyError(error) == error.message)
}

@Test func openRouterStreamErrorsRetainProviderStatusAndReason() async throws {
    let payload = #"{"error":{"message":"Provider returned error","code":503,"metadata":{"provider_name":"Example provider","raw":"Upstream temporarily unavailable","error_type":"provider_unavailable"}}}"#
    let fetch: OpenRouterFetch = { _ in
        OpenRouterHTTPResponse(statusCode: 200, lines: AsyncThrowingStream { continuation in
            continuation.yield("data: \(payload)")
            continuation.finish()
        })
    }
    do {
        _ = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
            key: "test-key", model: "reflection/beam-1.0-501b-a23b", instructions: "Test",
            messages: [], onDelta: { _ in }, onSearching: {}, fetch: fetch
        ))
        Issue.record("Expected the provider error to be thrown")
    } catch let error as OpenRouterHTTPError {
        #expect(error.status == 503)
        #expect(error.message.contains("Example provider"))
        #expect(error.message.contains("Upstream temporarily unavailable"))
        #expect(error.message.contains("provider_unavailable"))
    }
}

@Test(arguments: [
    (400, #"{"error":{"message":"No endpoints found that support image input","code":400}}"#),
    (422, #"{"error":{"message":"Provider returned error","code":422,"metadata":{"provider_name":"DeepSeek","raw":"{\"error\":{\"message\":\"This model does not support image_url content parts\"}}"}}}"#),
    (400, #"{"error":{"message":"Vision is not supported by this model","code":400}}"#),
])
func openRouterVisionUnsupportedErrorsAdviseSwitchingModelAndRetrying(status: Int, body: String) {
    let error = OpenRouterClient.extractError(status: status, bodyText: body)
    #expect(error.status == status)
    #expect(error.isVisionUnsupported)
    #expect(error.message.localizedCaseInsensitiveContains("vision-capable"))
    #expect(error.message.localizedCaseInsensitiveContains("retry"))
    #expect(error.message.contains("HTTP status: \(status)"))
}

@Test(arguments: [400, 422])
func openRouterStreamTurnSkipsToollessFallbackOnVisionUnsupportedError(status: Int) async throws {
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var count = 0
        func increment() { lock.withLock { count += 1 } }
        func value() -> Int { lock.withLock { count } }
    }
    let counter = Counter()
    let body = #"{"error":{"message":"Model does not support image input","code":\#(status)}}"#
    let fetch: OpenRouterFetch = { _ in
        counter.increment()
        return OpenRouterHTTPResponse(
            statusCode: status,
            lines: AsyncThrowingStream { $0.finish() },
            errorBody: body
        )
    }

    do {
        _ = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
            key: "test-key",
            model: "deepseek/deepseek-v4.1-flash",
            instructions: "Test",
            messages: [ChatMessage(id: "u1", role: "user", text: "What is this?")],
            onDelta: { _ in },
            onSearching: {},
            fetch: fetch
        ))
        Issue.record("Expected vision-unsupported error to be thrown")
    } catch let error as OpenRouterHTTPError {
        #expect(error.status == status)
        #expect(error.isVisionUnsupported)
        #expect(error.message.localizedCaseInsensitiveContains("vision-capable"))
        #expect(counter.value() == 1)
    }
}

@Test func openRouterStreamTurnStillFallsBackWithoutToolsOnNonVision400() async throws {
    final class Counter: @unchecked Sendable {
        let lock = NSLock()
        var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
        func value() -> Int { lock.withLock { count } }
    }
    let counter = Counter()
    let fetch: OpenRouterFetch = { _ in
        if counter.next() == 1 {
            return OpenRouterHTTPResponse(
                statusCode: 400,
                lines: AsyncThrowingStream { $0.finish() },
                errorBody: #"{"error":{"message":"Tool use is not supported by this model","code":400}}"#
            )
        }
        return OpenRouterHTTPResponse(
            statusCode: 200,
            lines: AsyncThrowingStream { continuation in
                continuation.yield(#"data: {"choices":[{"delta":{"content":"Toolless reply"}}]}"#)
                continuation.yield("data: [DONE]")
                continuation.finish()
            }
        )
    }

    let reply = try await OpenRouterClient.streamTurn(OpenRouterStreamOptions(
        key: "test-key",
        model: "example/text-model",
        instructions: "Test",
        messages: [ChatMessage(id: "u1", role: "user", text: "Hello")],
        onDelta: { _ in },
        onSearching: {},
        fetch: fetch
    ))
    #expect(reply == "Toolless reply")
    #expect(counter.value() == 2)
}

@Test func chatSessionTracksFailedUserMessageIdAndRetriesImageOnlyTurnInPlaceAcrossModelSwitch() throws {
    var session = ChatSession()
    let models = [
        ChatModel(model: "deepseek/deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash"),
        ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini"),
    ]
    session.receive(BridgeEvent(type: "ready", models: models, model: "deepseek/deepseek-v4.1-flash"))

    let attachment = ImageAttachment(id: "img-1", mediaType: "image/png", width: 100, height: 80, byteSize: 512)
    let sentText = session.beginSend("", attachments: [attachment])
    #expect(sentText == "")
    let userMessageId = try #require(session.messages.last?.id)
    let firstExecutionID = try #require(session.executionID)

    // Simulate a partial assistant delta before an error occurs.
    session.receive(BridgeEvent(type: "delta", itemId: "a1", delta: "Partial", executionID: firstExecutionID))
    session.receive(BridgeEvent(
        type: "error",
        conversationId: "conv-1",
        message: "This model doesn’t support image inputs. Switch to a vision-capable OpenRouter model and click Retry.",
        busy: false,
        executionID: firstExecutionID
    ))

    #expect(session.failed)
    #expect(session.conversationId == "conv-1")
    #expect(session.failedUserMessageId == userMessageId)
    #expect(session.canRetry)

    // Switching models preserves retryability for the failed user message.
    let changed = session.beginModelChange("openai/gpt-4.1-mini")
    #expect(changed)
    session.receive(BridgeEvent(type: "modelSelected", model: "openai/gpt-4.1-mini"))
    #expect(session.selectedModel == "openai/gpt-4.1-mini")
    #expect(session.canRetry)
    #expect(session.failedUserMessageId == userMessageId)

    let retryMessageId = session.beginRetry()
    #expect(retryMessageId == userMessageId)
    let retryExecutionID = try #require(session.executionID)
    #expect(retryExecutionID != firstExecutionID)
    #expect(session.streaming)
    #expect(session.messages.count == 1)
    #expect(session.messages[0].id == userMessageId)
    #expect(session.messages[0].attachments == [attachment])

    session.receive(BridgeEvent(type: "message", itemId: "a2", text: "Looks great.", executionID: retryExecutionID))
    session.receive(BridgeEvent(type: "done", conversationId: "conv-1", executionID: retryExecutionID))
    #expect(!session.canRetry)
    #expect(session.failedUserMessageId == nil)
    #expect(session.messages.map(\.id) == [userMessageId, "a2"])
}

@Test func chatClientRetriesFailedImageTurnInPlaceAfterSwitchingToVisionModel() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("or-retry-img-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let configURL = root.appendingPathComponent("openrouter.json")
    let stateURL = root.appendingPathComponent("state.json")
    let models = [
        ChatModel(model: "deepseek/deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash"),
        ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini"),
    ]
    try OpenRouterClient.saveConfig(key: "test-key", models: models, to: configURL)

    let imageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02, 0x03])
    let draftAttachment = DraftImageAttachment(
        id: "att-retry-1",
        mediaType: "image/png",
        width: 32,
        height: 24,
        data: imageBytes
    )

    final class RequestLog: @unchecked Sendable {
        let lock = NSLock()
        var modelsRequested = [String]()
        var lastMessages = [[String: Any]]()
        func record(model: String, messages: [[String: Any]]) {
            lock.withLock {
                modelsRequested.append(model)
                lastMessages = messages
            }
        }
        func snapshot() -> ([String], [[String: Any]]) {
            lock.withLock { (modelsRequested, lastMessages) }
        }
    }
    let log = RequestLog()

    let fetch: OpenRouterFetch = { request in
        let body = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let requestedModel = try #require(payload["model"] as? String)
        let messages = try #require(payload["messages"] as? [[String: Any]])
        log.record(model: requestedModel, messages: messages)

        if requestedModel == "deepseek/deepseek-v4.1-flash" {
            return OpenRouterHTTPResponse(
                statusCode: 400,
                lines: AsyncThrowingStream { $0.finish() },
                errorBody: #"{"error":{"message":"No endpoints found that support image input","code":400}}"#
            )
        }
        return OpenRouterHTTPResponse(
            statusCode: 200,
            lines: AsyncThrowingStream { continuation in
                continuation.yield(#"data: {"choices":[{"delta":{"content":"I see the image."}}]}"#)
                continuation.yield("data: [DONE]")
                continuation.finish()
            }
        )
    }

    let options = ChatClientOptions(
        openRouterFetch: fetch,
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:]
    )
    let client = ChatClient(options: options)
    let (events, sink) = AsyncStream<BridgeEvent>.makeStream()
    client.onTurnEvent = { sink.yield($0) }
    var eventStream = events.makeAsyncIterator()

    _ = try await client.connect()
    try await client.send("What is in this?", attachments: [draftAttachment], userMessageId: "u-img-1")

    var failedEvent: BridgeEvent?
    while let event = await eventStream.next() {
        if event.type == "error" {
            failedEvent = event
            break
        }
    }
    let errorEvent = try #require(failedEvent)
    #expect(errorEvent.message?.localizedCaseInsensitiveContains("vision-capable") == true)
    let cid = try #require(errorEvent.conversationId)
    #expect(StateStore.loadAttachmentData(conversationId: cid, attachment: draftAttachment.metadata, stateURL: stateURL, env: [:]) == imageBytes)
    #expect(log.snapshot().0 == ["deepseek/deepseek-v4.1-flash"])

    // Switch to a vision-capable model and retry in place.
    _ = try await client.selectModel("openai/gpt-4.1-mini")
    try await client.retry(userMessageId: "u-img-1")

    var completedEvent: BridgeEvent?
    while let event = await eventStream.next() {
        if event.type == "done" {
            completedEvent = event
            break
        }
    }
    #expect(completedEvent?.conversationId == cid)

    let (requestedModels, lastMessages) = log.snapshot()
    #expect(requestedModels == ["deepseek/deepseek-v4.1-flash", "openai/gpt-4.1-mini"])
    let userMessages = lastMessages.filter { ($0["role"] as? String) == "user" }
    #expect(userMessages.count == 1)
    let parts = try #require(userMessages[0]["content"] as? [[String: Any]])
    #expect(parts.contains { ($0["type"] as? String) == "text" && ($0["text"] as? String) == "What is in this?" })
    let expectedDataURL = "data:image/png;base64,\(imageBytes.base64EncodedString())"
    #expect(parts.contains {
        ($0["type"] as? String) == "image_url" &&
        (($0["image_url"] as? [String: Any])?["url"] as? String) == expectedDataURL
    })

    await client.close()

    let reopened = ChatClient(options: options)
    let restored = try await reopened.connect()
    #expect(restored.messages.count == 2)
    #expect(restored.messages[0].id == "u-img-1")
    #expect(restored.messages[0].attachments == [draftAttachment.metadata])
    #expect(restored.messages[1].text == "I see the image.")
    await reopened.close()
}
