import Foundation
import Testing
@testable import ChatCore

private func posixPermissions(at url: URL) throws -> Int {
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    return ((attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o777
}

@Test func newChatPreservesPriorConversationWithPrivatePermissionsAndSkipsBlankChats() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-persist-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)
    let stub = HistoryOpenRouterStub(replies: [
        "Start in Alfama and ride Tram 28.",
        "Task groups bind child task lifetimes to a lexical scope.",
    ])
    let options = ChatClientOptions(
        openRouterFetch: { try await stub.fetch($0) },
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:]
    )
    let rpc = FakeCodexTransport()
    rpc.failStart = true
    let client = ChatClient(rpc: rpc, options: options)

    let initial = try await client.connect()
    #expect(initial.conversationId == nil)
    #expect(client.savedConversations().isEmpty)

    // Blank New Chats must never become saved conversations.
    let blank1 = try await client.newChat()
    let blank2 = try await client.newChat()
    #expect(blank1.conversationId == nil)
    #expect(blank2.conversationId == nil)
    #expect(client.savedConversations().isEmpty)

    // First real conversation.
    try await sendHistoryOpenRouterTurn(
        client: client,
        text: "Can you please help me plan a weekend trip to Lisbon?",
        userMessageId: "u1"
    )
    let id1 = try #require(client.conversationId)

    // Starting New Chat must preserve Conversation 1 and not persist the blank chat.
    let afterNewChat = try await client.newChat()
    #expect(afterNewChat.conversationId == nil)
    #expect(afterNewChat.messages.isEmpty)
    let savedAfterNewChat = client.savedConversations()
    #expect(savedAfterNewChat.count == 1)
    #expect(savedAfterNewChat[0].id == id1)
    #expect(savedAfterNewChat[0].title == "Plan a weekend trip to Lisbon")
    #expect(savedAfterNewChat[0].messages.map(\.text) == [
        "Can you please help me plan a weekend trip to Lisbon?",
        "Start in Alfama and ride Tram 28.",
    ])

    // Second real conversation persists individually alongside the first.
    try await sendHistoryOpenRouterTurn(
        client: client,
        text: "Explain Swift structured concurrency",
        userMessageId: "u2"
    )
    let id2 = try #require(client.conversationId)
    #expect(id2 != id1)

    let allSaved = client.savedConversations()
    #expect(allSaved.count == 2)
    let firstRecord = try #require(allSaved.first { $0.id == id1 })
    let secondRecord = try #require(allSaved.first { $0.id == id2 })
    #expect(firstRecord.title == "Plan a weekend trip to Lisbon")
    #expect(secondRecord.title == "Explain Swift structured concurrency")
    #expect(firstRecord.messages.count == 2)
    #expect(secondRecord.messages.count == 2)

    // Verify 0700 directories and 0600 files.
    let conversationsDir = StateStore.conversationsDirectory(stateURL: stateURL, env: [:])
    #expect(try posixPermissions(at: dir) == 0o700)
    #expect(try posixPermissions(at: stateURL) == 0o600)
    #expect(try posixPermissions(at: conversationsDir) == 0o700)
    #expect(try posixPermissions(at: conversationsDir.appendingPathComponent("\(id1).json")) == 0o600)
    #expect(try posixPermissions(at: conversationsDir.appendingPathComponent("\(id2).json")) == 0o600)

    await client.close()
}

@Test func legacyV3StateMigratesNonEmptyAndEmptyConversationsOnLoad() async throws {
    // Case 1: Non-empty legacy v3 OpenRouter state migrates to a saved conversation and reopens as active without Codex fields.
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-v3-nonempty-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stateURL = dir.appendingPathComponent("state.json")
        let configURL = dir.appendingPathComponent("openrouter.json")
        let routerModel = OpenRouterClient.defaultModels[0].model
        try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

        let legacyPayload: [String: Any] = [
            "version": 3,
            "threadId": "legacy-codex-thread",
            "model": routerModel,
            "updatedAt": "2026-04-01T10:00:00Z",
            "codexSyncedCount": 1,
            "messages": [
                ["id": "u1", "role": "user", "text": "Please summarize the Odyssey", "reasoning": "should-be-dropped"],
                ["id": "a1", "role": "assistant", "text": "Odysseus journeys home to Ithaca.", "reasoning": "private beam thought"],
            ],
            "lastCodexSend": [
                "threadId": "legacy-codex-thread",
                "clientId": "u1",
                "userMessageId": "u1",
                "wireText": "Please summarize the Odyssey",
                "delivery": "unconfirmed",
            ],
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyPayload, options: [.prettyPrinted, .sortedKeys])
        try legacyData.write(to: stateURL)

        let fixtureNow = try #require(StateStore.parseTimestamp("2026-04-03T10:00:00Z"))
        let options = ChatClientOptions(openRouterConfigURL: configURL, stateURL: stateURL, env: [:], now: { fixtureNow })
        let rpc = FakeCodexTransport()
        rpc.failStart = true
        let client = ChatClient(rpc: rpc, options: options)
        let ready = try await client.connect()

        let migratedId = try #require(ready.conversationId)
        #expect(ready.model == routerModel)
        #expect(ready.messages == [
            ChatMessage(id: "u1", role: "user", text: "Please summarize the Odyssey", reasoning: nil),
            ChatMessage(id: "a1", role: "assistant", text: "Odysseus journeys home to Ithaca.", reasoning: "private beam thought"),
        ])

        let saved = client.savedConversations()
        #expect(saved.count == 1)
        #expect(saved[0].id == migratedId)
        #expect(saved[0].title == "Summarize the Odyssey")
        #expect(saved[0].createdAt == "2026-04-01T10:00:00Z")
        #expect(saved[0].updatedAt == "2026-04-01T10:00:00Z")

        let conversationsDir = StateStore.conversationsDirectory(stateURL: stateURL, env: [:])
        #expect(try posixPermissions(at: stateURL) == 0o600)
        #expect(try posixPermissions(at: conversationsDir) == 0o700)
        #expect(try posixPermissions(at: conversationsDir.appendingPathComponent("\(migratedId).json")) == 0o600)
        await client.close()

        // Reconnecting does not duplicate the migrated conversation and preserves the same local ID.
        let reopenRPC = FakeCodexTransport()
        reopenRPC.failStart = true
        let reopened = ChatClient(rpc: reopenRPC, options: options)
        let secondReady = try await reopened.connect()
        #expect(secondReady.conversationId == migratedId)
        #expect(reopened.savedConversations().map(\.id) == [migratedId])
        await reopened.close()
    }

    // Case 2: Empty legacy v3 state preserves only its selected OpenRouter model as a blank active conversation.
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-v3-empty-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stateURL = dir.appendingPathComponent("state.json")
        let configURL = dir.appendingPathComponent("openrouter.json")
        let routerModel = OpenRouterClient.defaultModels[0].model
        try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

        let emptyLegacy: [String: Any] = [
            "version": 3,
            "threadId": "stale-empty-thread",
            "model": routerModel,
            "updatedAt": "2026-04-01T10:00:00Z",
            "messages": [],
        ]
        try JSONSerialization.data(withJSONObject: emptyLegacy).write(to: stateURL)

        let fixtureNow = try #require(StateStore.parseTimestamp("2026-04-03T10:00:00Z"))
        let options = ChatClientOptions(openRouterConfigURL: configURL, stateURL: stateURL, env: [:], now: { fixtureNow })
        let rpc = FakeCodexTransport()
        rpc.failStart = true
        let client = ChatClient(rpc: rpc, options: options)
        let ready = try await client.connect()

        #expect(ready.conversationId == nil)
        #expect(ready.messages.isEmpty)
        #expect(ready.model == routerModel)
        #expect(ready.threadId != "stale-empty-thread")
        #expect(!rpc.calls.contains { $0.method == "thread/resume" })
        #expect(client.savedConversations().isEmpty)
        #expect(try posixPermissions(at: stateURL) == 0o600)
        await client.close()
    }
}

@Test func updatedAtChangesOnlyOnMessageActivityAndNotOnReopenOrModelSelection() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-updated-at-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    let routerModel = OpenRouterClient.defaultModels[0].model
    let secondModel = OpenRouterClient.defaultModels[1].model
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

    let baseDate = Date(timeIntervalSince1970: 1_777_629_600) // 2026-05-01T10:00:00Z
    let clock = HistoryTestClock(baseDate)
    let stub = HistoryOpenRouterStub(replies: ["Initial answer"])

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
    try await sendHistoryOpenRouterTurn(client: client, text: "Initial question", userMessageId: "u1")
    let id = try #require(client.conversationId)
    let t0 = StateStore.formatTimestamp(baseDate)
    let initialSaved = try #require(StateStore.loadConversation(id: id, stateURL: stateURL, env: [:]))
    #expect(initialSaved.createdAt == t0)
    #expect(initialSaved.updatedAt == t0)

    // 1. Selecting a different model must NOT bump updatedAt.
    clock.advance(by: 3600)
    _ = try await client.selectModel(secondModel)
    let afterModelSwitch = try #require(StateStore.loadConversation(id: id, stateURL: stateURL, env: [:]))
    #expect(afterModelSwitch.model == secondModel)
    #expect(afterModelSwitch.updatedAt == t0)
    #expect(afterModelSwitch.createdAt == t0)

    // 2. Listing/reading saved conversations must NOT bump updatedAt.
    clock.advance(by: 3600)
    _ = client.savedConversations()
    #expect(StateStore.loadConversation(id: id, stateURL: stateURL, env: [:])?.updatedAt == t0)
    await client.close()

    // 3. Reopening/reconnecting must NOT bump updatedAt.
    clock.advance(by: 3600)
    let reopenRPC = FakeCodexTransport()
    reopenRPC.failStart = true
    let reopened = ChatClient(rpc: reopenRPC, options: options)
    let reopenedReady = try await reopened.connect()
    #expect(reopenedReady.conversationId == id)
    #expect(StateStore.loadConversation(id: id, stateURL: stateURL, env: [:])?.updatedAt == t0)

    // 4. Stopping an OpenRouter turn IS message activity and DOES bump updatedAt.
    _ = try await reopened.selectModel(routerModel)
    stub.hold()
    clock.advance(by: 3600)
    let stoppedTimestamp = StateStore.formatTimestamp(clock.now())
    let executionID = UUID()
    try reopened.acceptSend("Stop me", userMessageId: "u2", executionID: executionID)
    reopened.requestStop(executionID: executionID)
    let afterStop = try #require(StateStore.loadConversation(id: id, stateURL: stateURL, env: [:]))
    #expect(afterStop.createdAt == t0)
    #expect(afterStop.updatedAt == stoppedTimestamp)
    await reopened.close()
}

@Test func restartReopensLastActiveOrBlankNewChatWithoutImportingExternalCodexThreads() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-restart-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    let routerModel = OpenRouterClient.defaultModels[0].model
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

    let clock = HistoryTestClock(Date(timeIntervalSince1970: 1_777_629_600))
    let stub = HistoryOpenRouterStub(replies: [
        "Feed your starter twice daily.",
        "Break them in on short trails first.",
    ])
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
    try await sendHistoryOpenRouterTurn(client: client, text: "First topic about sourdough", userMessageId: "c1-u1")
    let id1 = try #require(client.conversationId)

    clock.advance(by: 60)
    _ = try await client.newChat()
    try await sendHistoryOpenRouterTurn(client: client, text: "Second topic about hiking boots", userMessageId: "c2-u1")
    let id2 = try #require(client.conversationId)
    await client.close()

    // 1. Restarting reopens the last-active saved conversation (Conversation 2).
    let restartRPC = FakeCodexTransport()
    restartRPC.failStart = true
    let restarted = ChatClient(rpc: restartRPC, options: options)
    let restoredActive = try await restarted.connect()
    #expect(restoredActive.conversationId == id2)
    #expect(restoredActive.messages.map(\.text) == [
        "Second topic about hiking boots",
        "Break them in on short trails first.",
    ])
    #expect(restarted.savedConversations().map(\.id) == [id2, id1])

    // 2. Leaving the panel on a blank New Chat reopens as a blank New Chat while preserving saved conversations.
    _ = try await restarted.selectModel(routerModel)
    let blank = try await restarted.newChat()
    #expect(blank.conversationId == nil)
    #expect(blank.messages.isEmpty)
    await restarted.close()

    let afterBlankRPC = FakeCodexTransport()
    afterBlankRPC.failStart = true
    let afterBlank = ChatClient(rpc: afterBlankRPC, options: options)
    let restoredBlank = try await afterBlank.connect()
    #expect(restoredBlank.conversationId == nil)
    #expect(restoredBlank.messages.isEmpty)
    #expect(restoredBlank.model == routerModel)
    #expect(afterBlank.savedConversations().map(\.id) == [id2, id1])
    await afterBlank.close()

    // 3. Reconnecting completely offline while left on a blank New Chat still exposes saved conversations locally.
    try OpenRouterClient.saveConfig(key: "", to: configURL)
    let offlineRPC = FakeCodexTransport()
    offlineRPC.failStart = true
    let offlineClient = ChatClient(rpc: offlineRPC, options: options)
    let offlineReady = try await offlineClient.connect()
    #expect(offlineReady.conversationId == nil)
    #expect(offlineReady.messages.isEmpty)
    #expect(offlineReady.offlineReason != nil)
    #expect(offlineClient.savedConversations().map(\.id) == [id2, id1])
    await offlineClient.close()
}
