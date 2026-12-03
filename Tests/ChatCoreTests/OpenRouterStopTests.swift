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
