import Foundation
import Testing
@testable import ChatCore

@Test func closeBeforeOpenRouterDispatchSavesTheSubmission() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("or-close-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let configURL = root.appendingPathComponent("openrouter.json")
    let stateURL = root.appendingPathComponent("state.json")
    let model = OpenRouterClient.defaultModels[0].model
    try OpenRouterClient.saveConfig(key: "test-key", to: configURL)
    let earlier = ChatMessage(id: "earlier", role: "user", text: "Earlier prompt")
    try StateStore.save(model: model, to: stateURL, messages: [earlier], env: [:])
    let options = ChatClientOptions(
        openRouterFetch: { _ in
            Issue.record("The outgoing execution reached OpenRouter after handoff")
            return OpenRouterHTTPResponse(statusCode: 200, lines: AsyncThrowingStream { $0.finish() })
        },
        openRouterConfigURL: configURL, stateURL: stateURL, env: [:]
    )
    let outgoing = ChatClient(options: options)
    _ = try await outgoing.connect()
    let queued = ChatMessage(id: "queued", role: "user", text: "The submitted prompt")
    let executionID = UUID()
    try outgoing.acceptSend(queued.text, userMessageId: queued.id, executionID: executionID)
    await outgoing.close()

    let replacement = ChatClient(options: options)
    #expect(try await replacement.connect().messages == [earlier, queued])
    let saved = try #require(StateStore.load(from: stateURL))
    #expect(saved.messages == [earlier, queued])

    _ = try await replacement.newChat()
    let newerState = try Data(contentsOf: stateURL)
    try await outgoing.startSend(executionID: executionID)
    #expect(try Data(contentsOf: stateURL) == newerState)
    await replacement.close()
}
