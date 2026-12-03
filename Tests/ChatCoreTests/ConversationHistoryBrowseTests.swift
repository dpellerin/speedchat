import Foundation
import Testing
@testable import ChatCore

@Test func listHistoryReturnsRecentEntriesWithLatestPreviewExcludingBeamReasoning() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-list-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    let regularModel = "openrouter/regular-test"
    let beamModel = "openrouter/beam-test"
    try OpenRouterClient.saveConfig(
        key: "sk-or-test",
        models: [
            ChatModel(model: regularModel, displayName: "Regular Test", provider: "openrouter"),
            ChatModel(model: beamModel, displayName: "Beam Test", provider: "openrouter"),
        ],
        to: configURL
    )
    let clock = HistoryTestClock(Date(timeIntervalSince1970: 1_750_000_000))
    let fetch: OpenRouterFetch = { request in
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let requestedModel = body?["model"] as? String
        if requestedModel == beamModel {
            return openRouterHistoryReply(
                "Visible final\n  answer from Beam.",
                reasoning: "SECRET BEAM CHAIN OF THOUGHT"
            )
        }
        return openRouterHistoryReply("Flat burrs highlight clarity.\nConical burrs add body.")
    }
    let options = ChatClientOptions(
        openRouterFetch: fetch,
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { clock.now() }
    )

    let rpc = FakeCodexTransport()
    rpc.failStart = true
    let client = ChatClient(rpc: rpc, options: options)
    let firstReady = try await client.connect()
    try await sendHistoryOpenRouterTurn(client: client, text: "Please compare espresso grinders", userMessageId: "c1-u1")
    let id1 = try #require(client.conversationId)

    clock.advance(by: 120)
    _ = try await client.newChat()
    _ = try await client.selectModel(beamModel)
    try await sendHistoryOpenRouterTurn(client: client, text: "Explain quicksort stability", userMessageId: "c2-u1")
    let id2 = try #require(client.conversationId)

    // Blank new chat should not appear in History.
    _ = try await client.newChat()

    let entries = client.listHistory()
    #expect(entries.map(\.id) == [id2, id1])
    #expect(entries[0].title == "Explain quicksort stability")
    #expect(entries[0].preview == "Visible final answer from Beam.")
    #expect(!entries[0].preview.contains("SECRET BEAM"))
    #expect(entries[0].model == beamModel)
    #expect(entries[0].messageCount == 2)

    #expect(entries[1].title == "Compare espresso grinders")
    #expect(entries[1].preview == "Flat burrs highlight clarity. Conical burrs add body.")
    #expect(entries[1].model == firstReady.model)
    #expect(entries[1].messageCount == 2)

    await client.close()
}

@Test func openConversationResumesLocallyWithoutCodexRPCAndRestoresModelWithFallback() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-open-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    let routerA = "openrouter/alpha"
    let routerB = "openrouter/beta"
    try OpenRouterClient.saveConfig(
        key: "sk-or-test",
        models: [
            ChatModel(model: routerA, displayName: "Alpha", provider: "openrouter"),
            ChatModel(model: routerB, displayName: "Beta", provider: "openrouter"),
        ],
        to: configURL
    )
    let clock = HistoryTestClock(Date(timeIntervalSince1970: 1_750_100_000))
    let fetch: OpenRouterFetch = { _ in openRouterHistoryReply("Router reply.") }
    let options = ChatClientOptions(
        openRouterFetch: fetch,
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { clock.now() }
    )

    let rpc = FakeCodexTransport()
    rpc.failStart = true
    let client = ChatClient(rpc: rpc, options: options)
    let firstReady = try await client.connect()
    try await sendHistoryOpenRouterTurn(client: client, text: "First router question", userMessageId: "c1-u1")
    let id1 = try #require(client.conversationId)
    let initialUpdatedAt1 = try #require(client.listHistory().first { $0.id == id1 }?.updatedAt)

    clock.advance(by: 300)
    _ = try await client.newChat()
    _ = try await client.selectModel(routerB)
    try await sendHistoryOpenRouterTurn(client: client, text: "Second router question", userMessageId: "c2-u1")
    let id2 = try #require(client.conversationId)

    // Switch back to Conversation 1: restores Conversation 1's model and does NOT bump updatedAt.
    clock.advance(by: 600)
    let opened1 = try client.openConversation(id: id1)
    #expect(opened1.conversationId == id1)
    #expect(opened1.messages.map(\.text) == ["First router question", "Router reply."])
    #expect(opened1.model == firstReady.model)
    #expect(opened1.offlineReason == nil)

    let afterOpenHistory = client.listHistory()
    #expect(afterOpenHistory.map(\.id) == [id2, id1])
    #expect(afterOpenHistory.first { $0.id == id1 }?.updatedAt == initialUpdatedAt1)

    // Remove routerA from OpenRouter config and reload, then switch to Conversation 1 from a blank chat on routerB:
    // unavailable saved model falls back to the currently selected valid model.
    try OpenRouterClient.saveConfig(
        key: "sk-or-test",
        models: [ChatModel(model: routerB, displayName: "Beta", provider: "openrouter")],
        to: configURL
    )
    _ = await client.reloadOpenRouter()
    _ = try await client.newChat()
    _ = try await client.selectModel(routerB)
    let openedFallback = try client.openConversation(id: id1)
    #expect(openedFallback.conversationId == id1)
    #expect(openedFallback.model == routerB)
    #expect(openedFallback.messages.map(\.text) == ["First router question", "Router reply."])

    // Activity on Conversation 1 bumps updatedAt ahead of Conversation 2.
    clock.advance(by: 60)
    try await sendHistoryOpenRouterTurn(client: client, text: "Follow-up", userMessageId: "c1-u2")
    #expect(client.listHistory().map(\.id) == [id1, id2])

    await client.close()
}

@Test func openConversationSupportsOfflineAndBusyGating() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-isolation-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "sk-or-test", to: configURL)
    let clock = HistoryTestClock(Date(timeIntervalSince1970: 1_750_200_000))
    let stub = HistoryOpenRouterStub(replies: ["All good.", "All good."])
    let options = ChatClientOptions(
        openRouterFetch: { try await stub.fetch($0) },
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { clock.now() }
    )

    let rpc = FakeCodexTransport()
    rpc.failStart = true
    let client = ChatClient(rpc: rpc, options: options)
    _ = try await client.connect()
    try await sendHistoryOpenRouterTurn(client: client, text: "First saved prompt", userMessageId: "c1-u1")
    let id1 = try #require(client.conversationId)

    clock.advance(by: 60)
    _ = try await client.newChat()
    try await sendHistoryOpenRouterTurn(client: client, text: "Clean conversation", userMessageId: "c2-u1")
    let id2 = try #require(client.conversationId)

    // Busy gating: openConversation throws while an active turn is running.
    stub.hold()
    let (done, doneSink) = AsyncStream<Void>.makeStream()
    client.onDone = { doneSink.yield() }
    let sendTask = Task {
        try? await client.send("In flight prompt", userMessageId: "c2-u2")
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while !client.busy, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(client.busy)
    #expect(throws: Error.self) {
        _ = try client.openConversation(id: id1)
    }
    stub.release(reply: "Finished.")
    await sendTask.value
    for await _ in done { break }
    await client.close()

    // Offline browsing and opening works locally without Codex or OpenRouter.
    try OpenRouterClient.saveConfig(key: "", to: configURL)
    let offlineRPC = FakeCodexTransport()
    offlineRPC.failStart = true
    let offlineClient = ChatClient(rpc: offlineRPC, options: options)
    let offlineInitial = try await offlineClient.connect()
    #expect(offlineInitial.offlineReason != nil)
    #expect(offlineClient.listHistory().map(\.id) == [id2, id1])

    let offlineOpened1 = try offlineClient.openConversation(id: id1)
    #expect(offlineOpened1.conversationId == id1)
    #expect(offlineOpened1.messages.map(\.text) == ["First saved prompt", "All good."])
    #expect(offlineOpened1.offlineReason != nil)
    #expect(offlineOpened1.models.isEmpty)
    await offlineClient.close()
}
