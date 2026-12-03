import Testing
import Foundation
@testable import ChatCore

private func sseStream(_ events: [[String: Any]]) -> OpenRouterHTTPResponse {
    let lines = AsyncThrowingStream<String, Error> { continuation in
        for event in events {
            if let data = try? JSONSerialization.data(withJSONObject: event),
               let text = String(data: data, encoding: .utf8) {
                continuation.yield("data: \(text)")
            }
        }
        continuation.yield("data: [DONE]")
        continuation.finish()
    }
    return OpenRouterHTTPResponse(statusCode: 200, lines: lines)
}

@Test(arguments: [0, 1])
func newChatClearsTheConversationAndKeepsTheSelectedModel(modelIndex: Int) async throws {
    let selectedModel = OpenRouterClient.defaultModels[modelIndex].model
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-reset-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)
    try StateStore.save(model: OpenRouterClient.defaultModels[0].model, to: stateURL, messages: [
        ChatMessage(id: "previous-user", role: "user", text: "Previous conversation."),
    ])
    let options = ChatClientOptions(openRouterConfigURL: configURL, stateURL: stateURL, env: [:])
    let client = ChatClient(options: options)
    _ = try await client.connect()
    let selected = try await client.selectModel(selectedModel)
    #expect(!selected.messages.isEmpty)

    let ready = try await client.newChat()
    #expect(ready.messages.isEmpty)
    #expect(ready.model == selectedModel)
    await client.close()

    let reopened = ChatClient(options: options)
    let restored = try await reopened.connect()
    #expect(restored.messages.isEmpty)
    #expect(restored.model == selectedModel)
    await reopened.close()
}

@Test func conversationContinuesAcrossModelSwitchesAndRestartsOnOpenRouter() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-continue-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    let firstModel = OpenRouterClient.defaultModels[0].model
    let secondModel = OpenRouterClient.defaultModels[1].model
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)
    let history = [
        ChatMessage(id: "saved-user", role: "user", text: "Remember orchard."),
        ChatMessage(id: "saved-reply", role: "assistant", text: "Orchard remembered."),
    ]
    try StateStore.save(model: firstModel, to: stateURL, messages: history)
    let fetch: OpenRouterFetch = { request in
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(body["model"] as? String == secondModel)
        #expect(messages.filter { $0["role"] as? String != "system" }.compactMap { $0["content"] as? String } == [
            "Remember orchard.", "Orchard remembered.", "What did I ask you to remember?",
        ])
        return sseStream([["choices": [["delta": ["content": "Orchard."]]]]])
    }
    let options = ChatClientOptions(openRouterFetch: fetch, openRouterConfigURL: configURL, stateURL: stateURL, env: [:])
    let client = ChatClient(options: options)
    let ready = try await client.connect()
    #expect(ready.messages == history)
    let switched = try await client.selectModel(secondModel)
    #expect(switched.model == secondModel)
    #expect(switched.messages == history)

    let (done, completion) = AsyncStream<Bool>.makeStream()
    client.onDone = { completion.yield(true) }
    client.onError = { _ in completion.yield(false) }
    try await client.send("What did I ask you to remember?")
    var responses = done.makeAsyncIterator()
    #expect(await responses.next() == true)
    await client.close()

    let reopened = ChatClient(options: options)
    let restored = try await reopened.connect()
    #expect(restored.messages.prefix(2).elementsEqual(history))
    #expect(restored.messages.dropFirst(2).map(\.text) == ["What did I ask you to remember?", "Orchard."])
    await reopened.close()
}

@Test func defaultOpenRouterLineupAndModelParsing() throws {
    #expect(OpenRouterClient.defaultModels.map(\.model) == [
        "deepseek/deepseek-v4.1-flash",
        "mistralai/mistral-large-4-0",
        "qwen/qwen3.8-flash",
        "moonshotai/kimi-k3",
        "z-ai/glm-5.3-flashx",
        "google/gemma-4-26b-a4b-it",
        "deepseek/deepseek-v4-pro-0813",
    ])

    let parsed = OpenRouterClient.parseModels("deepseek/deepseek-v4.1-flash | DeepSeek Flash\nqwen/qwen3.8-flash\ndeepseek/deepseek-v4.1-flash | Duplicate")
    #expect(parsed == [
        ChatModel(model: "deepseek/deepseek-v4.1-flash", displayName: "DeepSeek Flash"),
        ChatModel(model: "qwen/qwen3.8-flash", displayName: "Qwen 3.8 Flash"),
    ])
}

@Test func openRouterStreamsWithWebSearchAndCitations() async throws {
    let stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-or-client-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: stateDir) }
    let cfgURL = stateDir.appendingPathComponent("openrouter.json")
    let stateURL = stateDir.appendingPathComponent("state.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: cfgURL)

    final class FetchRecorder: @unchecked Sendable {
        var bodies = [[String: Any]]()
    }
    let recorder = FetchRecorder()

    let fakeFetch: OpenRouterFetch = { request in
        if let bodyData = request.httpBody,
           let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
            recorder.bodies.append(json)
        }
        if recorder.bodies.count == 1 {
            return sseStream([
                [
                    "choices": [
                        [
                            "delta": [
                                "tool_calls": [
                                    [
                                        "index": 0,
                                        "id": "call_1",
                                        "function": ["name": "web_search", "arguments": "{\"query\":\"Fresno weather\"}"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ])
        }
        return sseStream([
            ["choices": [["delta": ["content": "It is sunny in Fresno."]]]],
            [
                "choices": [
                    [
                        "delta": [
                            "annotations": [
                                [
                                    "type": "url_citation",
                                    "url_citation": ["url": "https://weather.example.com/fresno", "title": "Fresno Forecast"],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ])
    }

    let client = ChatClient(
        options: ChatClientOptions(openRouterFetch: fakeFetch, openRouterConfigURL: cfgURL, stateURL: stateURL, env: ["SPEEDCHAT_STATE_DIR": stateDir.path])
    )
    let ready = try await client.connect()
    #expect(ready.openRouterConfigured)
    #expect(ready.models == OpenRouterClient.defaultModels)
    #expect(ready.model == "deepseek/deepseek-v4.1-flash")

    final class TurnBox: @unchecked Sendable {
        var searched = false
        var messages = [String]()
    }
    let box = TurnBox()
    let (doneStream, doneCont) = AsyncStream<Void>.makeStream()
    client.onSearching = { box.searched = true }
    client.onMessage = { _, text in box.messages.append(text) }
    client.onDone = { doneCont.yield() }

    try await client.send("What is the weather in Fresno?")
    for await _ in doneStream { break }

    #expect(box.searched)
    #expect(recorder.bodies.count == 2)
    let plugins = recorder.bodies[1]["plugins"] as? [[String: Any]]
    #expect(plugins?.first?["id"] as? String == "web")
    #expect(box.messages.last?.contains("It is sunny in Fresno.") == true)
    #expect(box.messages.last?.contains("[Fresno Forecast](https://weather.example.com/fresno)") == true)

    await client.close()
}

@Test func clientStartsUnconfiguredWithoutApiKeyAndTransitionsToReadyOnReload() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("or-unconfigured-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cfgURL = dir.appendingPathComponent("openrouter.json")
    let stateURL = dir.appendingPathComponent("state.json")

    let fakeFetch: OpenRouterFetch = { _ in
        sseStream([["choices": [["delta": ["content": "Ready after reload!"]]]]])
    }
    let client = ChatClient(
        options: ChatClientOptions(openRouterFetch: fakeFetch, openRouterConfigURL: cfgURL, stateURL: stateURL, env: [:])
    )
    let initial = try await client.connect()
    #expect(!initial.openRouterConfigured)
    #expect(initial.models.isEmpty)
    #expect(initial.model.isEmpty)
    #expect(initial.messages.isEmpty)

    await #expect(throws: Error.self) { try await client.send("Hi") }

    try OpenRouterClient.saveConfig(key: "test-or-key", to: cfgURL)
    let reloaded = await client.reloadOpenRouter()
    #expect(reloaded.openRouterConfigured)
    #expect(reloaded.models == OpenRouterClient.defaultModels)
    #expect(reloaded.model == OpenRouterClient.defaultModels[0].model)

    let (doneStream, doneCont) = AsyncStream<String>.makeStream()
    client.onMessage = { _, text in doneCont.yield(text) }
    try await client.send("Hi")
    var reply = ""
    for await msg in doneStream { reply = msg; break }
    #expect(reply == "Ready after reload!")
    await client.close()
}

@Test func savedConversationReopensWhileUnconfiguredAndRemainsReadable() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("or-unconfigured-saved-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let options = ChatClientOptions(
        openRouterConfigURL: dir.appendingPathComponent("openrouter.json"), stateURL: stateURL, env: [:]
    )
    let messages = [ChatMessage(id: "saved-reply", role: "assistant", text: "You can visit after noon.")]
    try StateStore.save(model: "anthropic/claude-sonnet-4.6", to: stateURL, messages: messages)

    let client = ChatClient(options: options)
    let saved = try await client.connect()
    #expect(!saved.openRouterConfigured)
    #expect(saved.messages == messages)
    #expect(saved.model == "anthropic/claude-sonnet-4.6")
    #expect(saved.models.isEmpty)
    await client.close()
}

@Test func clientGatesConcurrentSendAndNewChatWhileTurnInFlight() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("or-busy-gating-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let cfgURL = dir.appendingPathComponent("openrouter.json")
    let stateURL = dir.appendingPathComponent("state.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: cfgURL)

    let (lines, sink) = AsyncThrowingStream<String, Error>.makeStream()
    let (started, startedSink) = AsyncStream<Void>.makeStream()
    let fetch: OpenRouterFetch = { _ in
        startedSink.yield()
        return OpenRouterHTTPResponse(statusCode: 200, lines: lines)
    }
    let client = ChatClient(
        options: ChatClientOptions(openRouterFetch: fetch, openRouterConfigURL: cfgURL, stateURL: stateURL, env: [:])
    )
    _ = try await client.connect()

    let (done, doneSink) = AsyncStream<Void>.makeStream()
    client.onDone = { doneSink.yield() }
    try await client.send("First prompt")
    for await _ in started { break }
    #expect(client.busy)

    await #expect(throws: Error.self) { try await client.send("duplicate") }
    await #expect(throws: Error.self) { _ = try await client.newChat() }
    await #expect(throws: Error.self) { _ = try await client.selectModel(OpenRouterClient.defaultModels[1].model) }

    sink.yield(#"data: {"choices":[{"delta":{"content":"Done."}}]}"#)
    sink.yield("data: [DONE]")
    sink.finish()
    for await _ in done { break }
    #expect(!client.busy)
    await client.close()
}
