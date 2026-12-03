import Foundation
import Testing
@testable import ChatCore

@Test func historyRetentionPresetsAndOrderingMatchSpec() {
    #expect(HistoryRetention.defaultPolicy == .days30)
    #expect(HistoryRetention.allCases == [.days7, .days30, .days90, .year1, .forever])
    #expect(HistoryRetention.allCases.map(\.displayName) == ["7 days", "30 days", "90 days", "1 year", "Forever"])
    #expect(HistoryRetention.allCases.map(\.days) == [7, 30, 90, 365, nil])

    #expect(HistoryRetention.days7.isShorter(than: .days30))
    #expect(HistoryRetention.days30.isShorter(than: .days90))
    #expect(HistoryRetention.days90.isShorter(than: .year1))
    #expect(HistoryRetention.year1.isShorter(than: .forever))
    #expect(!HistoryRetention.forever.isShorter(than: .days7))
    #expect(!HistoryRetention.days30.isShorter(than: .days30))
    #expect(!HistoryRetention.days90.isShorter(than: .days30))
}

@Test func connectAutomaticallyPrunesExpiredConversationsByUpdatedAtAndFallsBackToBlankNewChat() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-retention-launch-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

    let clock = HistoryTestClock(Date(timeIntervalSince1970: 1_760_000_000))
    func makeOptions(retention: HistoryRetention = .days30) -> ChatClientOptions {
        ChatClientOptions(
            openRouterFetch: { _ in openRouterHistoryReply("Reply.") },
            openRouterConfigURL: configURL,
            stateURL: stateURL,
            env: [:],
            now: { clock.now() },
            historyRetention: retention
        )
    }

    // Day 0: create Conversation 1.
    let rpc1 = FakeCodexTransport()
    rpc1.failStart = true
    let client1 = ChatClient(rpc: rpc1, options: makeOptions())
    _ = try await client1.connect()
    try await sendHistoryOpenRouterTurn(client: client1, text: "Old topic from day zero", userMessageId: "c1-u1")
    let idOld = try #require(client1.conversationId)

    // Day 20: create Conversation 2.
    clock.advance(days: 20)
    _ = try await client1.newChat()
    try await sendHistoryOpenRouterTurn(client: client1, text: "Recent topic from day twenty", userMessageId: "c2-u1")
    let idRecent = try #require(client1.conversationId)

    // Day 29: merely viewing Conversation 1 (active) must NOT reset its retention age.
    clock.advance(days: 9)
    _ = try client1.openConversation(id: idOld)
    await client1.close()

    // Day 31: Conversation 1 is 31 days old (> 30d) even though it was viewed on Day 29!
    // Conversation 2 is 11 days old (<= 30d) and must survive.
    clock.advance(days: 2)
    let relaunchRPC = FakeCodexTransport()
    relaunchRPC.failStart = true
    let relaunched = ChatClient(rpc: relaunchRPC, options: makeOptions(retention: .days30))
    let relaunchReady = try await relaunched.connect()

    // Last-active conversation (idOld) expired -> opens a blank New Chat.
    #expect(relaunchReady.conversationId == nil)
    #expect(relaunchReady.messages.isEmpty)
    #expect(!relaunchReady.resumed)
    // Only idRecent survives on disk.
    #expect(relaunched.listHistory().map(\.id) == [idRecent])
    #expect(StateStore.loadConversation(id: idOld, stateURL: stateURL, env: [:]) == nil)
    await relaunched.close()

    // Day 1000 with `.forever`: idRecent still survives and is never pruned.
    clock.advance(days: 969)
    let foreverRPC = FakeCodexTransport()
    foreverRPC.failStart = true
    let foreverClient = ChatClient(rpc: foreverRPC, options: makeOptions(retention: .forever))
    _ = try await foreverClient.connect()
    #expect(foreverClient.listHistory().map(\.id) == [idRecent])
    await foreverClient.close()
}

@Test func applyHistoryRetentionDryRunsPrunesAndResetsActiveOnlyWhenExpiredWithoutCodexRPCs() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-retention-apply-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

    let clock = HistoryTestClock(Date(timeIntervalSince1970: 1_761_000_000))
    let options = ChatClientOptions(
        openRouterFetch: { _ in openRouterHistoryReply("Reply.") },
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { clock.now() },
        historyRetention: .forever
    )

    let rpc = FakeCodexTransport()
    rpc.failStart = true
    let client = ChatClient(rpc: rpc, options: options)

    // Day 0: Conversation A (100 days old by Day 100)
    _ = try await client.connect()
    try await sendHistoryOpenRouterTurn(client: client, text: "Hundred day old topic", userMessageId: "a-u1")
    let idA = try #require(client.conversationId)

    // Day 80: Conversation B (20 days old by Day 100)
    clock.advance(days: 80)
    _ = try await client.newChat()
    try await sendHistoryOpenRouterTurn(client: client, text: "Twenty day old topic", userMessageId: "b-u1")
    let idB = try #require(client.conversationId)

    // Day 98: Conversation C (2 days old by Day 100)
    clock.advance(days: 18)
    let r3 = try await client.newChat()
    try await sendHistoryOpenRouterTurn(client: client, text: "Two day old topic", userMessageId: "c-u1")
    let idC = try #require(client.conversationId)

    // Advance to Day 100.
    clock.advance(days: 2)
    #expect(client.countSavedConversations() == 3)
    #expect(client.countExpiredConversations(for: .forever) == 0)
    #expect(client.countExpiredConversations(for: .year1) == 0)
    #expect(client.countExpiredConversations(for: .days90) == 1)
    #expect(client.countExpiredConversations(for: .days30) == 1)
    #expect(client.countExpiredConversations(for: .days7) == 2)

    // Dry-run counting must not delete anything.
    #expect(client.listHistory().map(\.id) == [idC, idB, idA])

    // Shortening to 30 days while active conversation C (2 days old) is fresh:
    // removes only A, preserves active conversation C.
    let prune30 = try client.applyHistoryRetention(.days30)
    #expect(prune30.removedCount == 1)
    #expect(!prune30.clearedActiveConversation)
    #expect(prune30.readyState == nil)
    #expect(client.conversationId == idC)
    #expect(client.listHistory().map(\.id) == [idC, idB])

    // Switch to Conversation B (20 days old), then shorten to 7 days:
    // removes active conversation B, resets to blank New Chat, keeps C.
    _ = try client.openConversation(id: idB)
    let prune7 = try client.applyHistoryRetention(.days7)
    #expect(prune7.removedCount == 1)
    #expect(prune7.clearedActiveConversation)
    let resetReady = try #require(prune7.readyState)
    #expect(resetReady.conversationId == nil)
    #expect(resetReady.messages.isEmpty)
    #expect(resetReady.model == r3.model)
    #expect(resetReady.offlineReason == nil)
    #expect(client.conversationId == nil)
    #expect(client.listHistory().map(\.id) == [idC])

    // Sending after active reset starts a fresh conversation cleanly.
    try await sendHistoryOpenRouterTurn(client: client, text: "Fresh prompt after prune", userMessageId: "fresh-u1")
    let idFresh = try #require(client.conversationId)
    #expect(idFresh != idB && idFresh != idC)
    #expect(client.listHistory().map(\.id) == [idFresh, idC])

    await client.close()
}

@Test func clearHistoryDeletesOnlyLocalRecordsWorksOfflineAndGatesWhileBusy() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-clear-all-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

    let clock = HistoryTestClock(Date(timeIntervalSince1970: 1_762_000_000))
    let stub = HistoryOpenRouterStub()
    let options = ChatClientOptions(
        openRouterFetch: { try await stub.fetch($0) },
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { clock.now() },
        historyRetention: .days30
    )

    let rpc = FakeCodexTransport()
    rpc.failStart = true
    let client = ChatClient(rpc: rpc, options: options)
    _ = try await client.connect()
    try await sendHistoryOpenRouterTurn(client: client, text: "First saved chat", userMessageId: "u1")

    clock.advance(by: 60)
    _ = try await client.newChat()
    try await sendHistoryOpenRouterTurn(client: client, text: "Second saved chat", userMessageId: "u2")
    #expect(client.countSavedConversations() == 2)

    // Busy gating: clearHistory throws while an active turn is running and deletes nothing.
    stub.hold()
    let (done, doneSink) = AsyncStream<Void>.makeStream()
    client.onDone = { doneSink.yield() }
    let sendTask = Task {
        try? await client.send("In flight prompt", userMessageId: "u3")
    }
    let deadline = ContinuousClock.now + .seconds(2)
    while !client.busy, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(client.busy)
    #expect(throws: Error.self) {
        _ = try client.clearHistory()
    }
    #expect(client.countSavedConversations() == 2)
    stub.release(reply: "Finished.")
    await sendTask.value
    for await _ in done { break }

    // Clear All online: removes all local records, resets active to blank New Chat.
    let cleared = try client.clearHistory()
    #expect(cleared.removedCount == 2)
    #expect(cleared.clearedActiveConversation)
    let clearedReady = try #require(cleared.readyState)
    #expect(clearedReady.conversationId == nil)
    #expect(clearedReady.messages.isEmpty)
    #expect(clearedReady.offlineReason == nil)
    #expect(client.conversationId == nil)
    #expect(client.listHistory().isEmpty)
    await client.close()

    // Save one conversation on disk and test Clear All while completely offline.
    try OpenRouterClient.saveConfig(key: "", to: configURL)
    let offlineConv = SavedConversation(
        id: "offline-conv-1",
        title: "Offline chat",
        createdAt: StateStore.formatTimestamp(clock.now()),
        updatedAt: StateStore.formatTimestamp(clock.now()),
        model: "anthropic/claude-sonnet-4.6",
        threadId: "openrouter-offline-1",
        messages: [ChatMessage(id: "ou1", role: "user", text: "Offline question")]
    )
    try StateStore.saveActiveConversation(offlineConv, to: stateURL)

    let offlineRPC = FakeCodexTransport()
    offlineRPC.failStart = true
    let offlineClient = ChatClient(rpc: offlineRPC, options: options)
    let offlineInitial = try await offlineClient.connect()
    #expect(offlineInitial.offlineReason != nil)
    #expect(offlineInitial.conversationId == "offline-conv-1")

    let offlineCleared = try offlineClient.clearHistory()
    #expect(offlineCleared.removedCount == 1)
    #expect(offlineCleared.clearedActiveConversation)
    let offlineReset = try #require(offlineCleared.readyState)
    #expect(offlineReset.conversationId == nil)
    #expect(offlineReset.messages.isEmpty)
    #expect(offlineReset.offlineReason != nil)
    #expect(offlineReset.models.isEmpty)
    #expect(offlineClient.listHistory().isEmpty)
    await offlineClient.close()
}
