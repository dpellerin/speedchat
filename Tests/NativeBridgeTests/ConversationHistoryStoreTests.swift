@testable import ChatCore
import Foundation
import Testing
@testable import SpeedChat

@Test func bridgeListsAndOpensSavedConversationsOnline() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-history-online-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let stateURL = root.appendingPathComponent("state.json")
    let configURL = root.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)
    let conv1 = SavedConversation(
        id: "conv-older",
        title: "Older trip",
        createdAt: "2026-04-01T10:00:00.000Z",
        updatedAt: "2026-04-01T10:00:00.000Z",
        model: "anthropic/claude-sonnet-4.6",
        messages: [
            ChatMessage(id: "u1", role: "user", text: "Plan Lisbon"),
            ChatMessage(id: "a1", role: "assistant", text: "Visit Alfama."),
        ]
    )
    let conv2 = SavedConversation(
        id: "conv-newer",
        title: "Newer recipe",
        createdAt: "2026-04-02T10:00:00.000Z",
        updatedAt: "2026-04-02T10:00:00.000Z",
        model: "anthropic/claude-sonnet-4.6",
        messages: [
            ChatMessage(id: "u2", role: "user", text: "Sourdough tips"),
            ChatMessage(id: "a2", role: "assistant", text: "Use warm water."),
        ]
    )
    try StateStore.saveActiveConversation(conv1, to: stateURL)
    try StateStore.saveActiveConversation(conv2, to: stateURL)

    let bridge = BridgeProcess()
    let (events, sink) = AsyncStream<BridgeEvent>.makeStream()
    let timeout = Task {
        try? await Task.sleep(for: .seconds(5))
        sink.finish()
    }
    defer { timeout.cancel() }

    let fixtureNow = try #require(StateStore.parseTimestamp("2026-04-03T10:00:00Z"))
    bridge.start(options: ChatClientOptions(
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { fixtureNow }
    )) { sink.yield($0) }

    var iter = events.makeAsyncIterator()
    let initial = try #require(await iter.next())
    #expect(initial.type == "ready")
    #expect(initial.conversationId == "conv-newer")

    // List History returns newest first.
    bridge.send(["type": "listHistory"])
    let historyEvent = try #require(await iter.next())
    #expect(historyEvent.type == "history")
    #expect(historyEvent.history?.map(\.id) == ["conv-newer", "conv-older"])

    bridge.send(["type": "openConversation", "conversationId": "conv-older"])
    let opened = try #require(await iter.next())
    #expect(opened.type == "ready")
    #expect(opened.conversationId == "conv-older")
    #expect(opened.messages?.map(\.text) == ["Plan Lisbon", "Visit Alfama."])

    await withCheckedContinuation { cont in
        bridge.close { cont.resume() }
    }
}

@Test func bridgeListsAndOpensSavedConversationsWhileUnconfigured() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-history-unconfigured-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let stateURL = root.appendingPathComponent("state.json")
    let conv1 = SavedConversation(
        id: "conv-1",
        title: "First offline chat",
        createdAt: "2026-04-01T10:00:00.000Z",
        updatedAt: "2026-04-01T10:00:00.000Z",
        model: "anthropic/claude-sonnet-4.6",
        messages: [ChatMessage(id: "u1", role: "user", text: "Hello offline 1")]
    )
    let conv2 = SavedConversation(
        id: "conv-2",
        title: "Second offline chat",
        createdAt: "2026-04-02T10:00:00.000Z",
        updatedAt: "2026-04-02T10:00:00.000Z",
        model: "anthropic/claude-sonnet-4.6",
        messages: [ChatMessage(id: "u2", role: "user", text: "Hello offline 2")]
    )
    try StateStore.saveActiveConversation(conv1, to: stateURL)
    try StateStore.saveActiveConversation(conv2, to: stateURL)

    let bridge = BridgeProcess()
    let (events, sink) = AsyncStream<BridgeEvent>.makeStream()
    let timeout = Task {
        try? await Task.sleep(for: .seconds(5))
        sink.finish()
    }
    defer { timeout.cancel() }

    let fixtureNow = try #require(StateStore.parseTimestamp("2026-04-03T10:00:00Z"))
    bridge.start(options: ChatClientOptions(
        openRouterConfigURL: root.appendingPathComponent("openrouter.json"),
        stateURL: stateURL,
        env: [:],
        now: { fixtureNow }
    )) { sink.yield($0) }

    var iter = events.makeAsyncIterator()
    let initial = try #require(await iter.next())
    #expect(initial.type == "unconfigured")
    #expect(initial.conversationId == "conv-2")

    bridge.send(["type": "listHistory"])
    let historyEvent = try #require(await iter.next())
    #expect(historyEvent.type == "history")
    #expect(historyEvent.history?.map(\.id) == ["conv-2", "conv-1"])

    bridge.send(["type": "openConversation", "conversationId": "conv-1"])
    let opened = try #require(await iter.next())
    #expect(opened.type == "unconfigured")
    #expect(opened.conversationId == "conv-1")
    #expect(opened.messages?.map(\.text) == ["Hello offline 1"])
    #expect(opened.models == [])
    #expect(opened.notice == ChatSession.unconfiguredNotice)

    await withCheckedContinuation { cont in
        bridge.close { cont.resume() }
    }
}

@MainActor
@Test func chatStoreGatesHistoryNavigatesPreservesPerConversationDraftsAndResetsOnHideOrNewChat() async throws {
    let backend = RecordingHistoryBackend()
    let store = ChatStore { backend }
    store.shouldFocusComposer = { true }

    // Connecting blocks History.
    store.connect()
    #expect(store.session.phase == .connecting)
    store.openHistory()
    #expect(!store.showingHistory)

    // Ready allows History and preserves active conversation's draft across switches.
    let models = [ChatModel(model: "anthropic/claude-sonnet-4.6", displayName: "Claude Sonnet 4.6")]
    let entryA = HistoryEntry(id: "conv-a", title: "Trip to Lisbon", updatedAt: "2026-04-02T10:00:00.000Z", preview: "Visit Alfama.", model: "gpt-6-luna", messageCount: 2)
    let entryB = HistoryEntry(id: "conv-b", title: "Sourdough starter", updatedAt: "2026-04-01T10:00:00.000Z", preview: "Feed twice daily.", model: "gpt-6-luna", messageCount: 2)
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: [ChatMessage(id: "a-u1", role: "user", text: "Plan Lisbon")],
        models: models,
        model: "gpt-6-luna"
    ))
    try await waitForHistoryCondition { store.session.phase == .ready }
    #expect(store.session.conversationId == "conv-a")

    store.draft = "Unsent Lisbon follow-up"

    // Active turn blocks History.
    store.send()
    #expect(store.session.streaming)
    store.openHistory()
    #expect(!store.showingHistory)
    backend.emit(BridgeEvent(type: "done", conversationId: "conv-a", executionID: store.session.executionID))
    try await waitForHistoryCondition { store.session.phase == .ready }

    // Draft cleared on send; write new unsent draft for Conversation A.
    #expect(store.draft.isEmpty)
    store.draft = "Draft for A"

    // Open History -> requests listHistory, highlights first entry.
    store.toggleHistory()
    #expect(store.showingHistory)
    #expect(backend.commands.last == ["type": "listHistory"])
    backend.emit(BridgeEvent(type: "history", history: [entryA, entryB]))
    try await waitForHistoryCondition { store.historyEntries.count == 2 }
    #expect(store.selectedHistoryIndex == 0)

    // Keyboard navigation clamps within bounds.
    store.moveHistorySelection(-1)
    #expect(store.selectedHistoryIndex == 0)
    store.moveHistorySelection(1)
    #expect(store.selectedHistoryIndex == 1)
    store.moveHistorySelection(1)
    #expect(store.selectedHistoryIndex == 1)

    // Abandoning via closeHistory leaves Conversation A and its Draft untouched.
    let focusBeforeAbandon = store.focusToken
    store.closeHistory()
    #expect(!store.showingHistory)
    #expect(store.session.conversationId == "conv-a")
    #expect(store.draft == "Draft for A")
    #expect(store.focusToken == focusBeforeAbandon + 1)

    // Reopen History, select Conversation B with ↓ + ↵ -> saves Draft for A, loads empty Draft for B.
    store.openHistory()
    backend.emit(BridgeEvent(type: "history", history: [entryA, entryB]))
    try await waitForHistoryCondition { store.historyEntries.count == 2 }
    store.moveHistorySelection(1)
    store.openSelectedHistoryConversation()
    #expect(!store.showingHistory)
    #expect(store.draft.isEmpty)
    #expect(backend.commands.last == ["type": "openConversation", "conversationId": "conv-b"])
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-b",
        messages: [ChatMessage(id: "b-u1", role: "user", text: "Sourdough tips")],
        models: models,
        model: "gpt-6-luna"
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-b" }

    // Write Draft for B, switch back to A -> restores Draft for A!
    store.draft = "Draft for B"
    store.openHistory()
    backend.emit(BridgeEvent(type: "history", history: [entryA, entryB]))
    try await waitForHistoryCondition { store.historyEntries.count == 2 }
    store.openSelectedHistoryConversation()
    #expect(store.draft == "Draft for A")
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: [ChatMessage(id: "a-u1", role: "user", text: "Plan Lisbon")],
        models: models,
        model: "gpt-6-luna"
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-a" }

    // Hiding the Panel while History is open abandons History and preserves active conversation & Draft.
    store.openHistory()
    #expect(store.showingHistory)
    store.hide()
    #expect(!store.showingHistory)
    #expect(store.session.conversationId == "conv-a")
    #expect(store.draft == "Draft for A")

    // Pressing ⌘N / New Chat while inside History closes History, starts a fresh empty Draft,
    // and preserves Conversation A's draft for later return.
    store.openHistory()
    #expect(store.showingHistory)
    store.newChat()
    #expect(!store.showingHistory)
    #expect(store.draft.isEmpty)
    #expect(backend.commands.last == ["type": "newChat"])
    backend.emit(BridgeEvent(type: "ready", conversationId: nil, messages: [], models: models, model: "gpt-6-luna"))
    try await waitForHistoryCondition { store.session.conversationId == nil && store.session.phase == .ready }

    // Switching back to Conversation B still has Draft for B intact.
    store.openHistory()
    backend.emit(BridgeEvent(type: "history", history: [entryA, entryB]))
    try await waitForHistoryCondition { store.historyEntries.count == 2 }
    store.moveHistorySelection(1)
    store.openSelectedHistoryConversation()
    #expect(store.draft == "Draft for B")
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-b",
        messages: [ChatMessage(id: "b-u1", role: "user", text: "Sourdough tips")],
        models: models,
        model: "gpt-6-luna"
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-b" }

    // History stays usable when unconfigured.
    backend.emit(BridgeEvent(type: "modelsUpdated", models: [], model: "", notice: ChatSession.unconfiguredNotice))
    try await waitForHistoryCondition { store.session.phase == .unconfigured }
    store.openHistory()
    #expect(store.showingHistory)
    backend.emit(BridgeEvent(type: "history", history: [entryA]))
    try await waitForHistoryCondition { store.historyEntries == [entryA] }
    store.openSelectedHistoryConversation()
    #expect(!store.showingHistory)
    #expect(store.draft == "Draft for A")
    backend.emit(BridgeEvent(
        type: "unconfigured",
        conversationId: "conv-a",
        messages: [ChatMessage(id: "a-u1", role: "user", text: "Plan Lisbon")],
        models: [],
        model: "anthropic/claude-sonnet-4.6",
        notice: ChatSession.unconfiguredNotice
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-a" && store.session.phase == .unconfigured }

    store.stop()
}

@MainActor
@Test func windowCoordinatorShowHistoryFromMenuShowsPanelAndInvokesHistoryCallback() {
    let workspace = MinimalWindowWorkspace()
    var showCount = 0
    var historyCount = 0
    var visibleWhenHistoryOpened = false
    let coordinator = WindowCoordinator(
        workspace: workspace,
        onShow: { showCount += 1 },
        onHide: {},
        onNewChat: {},
        onShowHistory: {
            historyCount += 1
            visibleWhenHistoryOpened = workspace.isPanelVisible
        }
    )

    coordinator.showHistoryFromMenu()
    #expect(workspace.isPanelVisible)
    #expect(workspace.isPanelKey)
    #expect(showCount == 1)
    #expect(historyCount == 1)
    #expect(visibleWhenHistoryOpened)

    // Calling again while already open keeps panel visible and triggers History again without hiding.
    coordinator.showHistoryFromMenu()
    #expect(workspace.isPanelVisible)
    #expect(showCount == 2)
    #expect(historyCount == 2)
}

@Test func bridgeSearchesHistoryAndForwardsScrollToMessageIdOnlineAndUnconfigured() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("bridge-history-search-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let stateURL = root.appendingPathComponent("state.json")
    let configURL = root.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)
    let convLisbon = SavedConversation(
        id: "conv-lisbon",
        title: "Portugal coastal itinerary",
        createdAt: "2026-04-01T10:00:00.000Z",
        updatedAt: "2026-04-01T10:00:00.000Z",
        model: "anthropic/claude-sonnet-4.6",
        messages: [
            ChatMessage(id: "m1", role: "user", text: "Plan a coastal trip."),
            ChatMessage(id: "m2", role: "assistant", text: "Start in Porto."),
            ChatMessage(id: "m3", role: "assistant", text: "Ride Tram 28 through Alfama at sunrise."),
        ]
    )
    let convBeam = SavedConversation(
        id: "conv-beam",
        title: "Roasting coffee",
        createdAt: "2026-04-02T10:00:00.000Z",
        updatedAt: "2026-04-02T10:00:00.000Z",
        model: "anthropic/claude-sonnet-4.6",
        messages: [
            ChatMessage(id: "b1", role: "user", text: "Medium roast advice"),
            ChatMessage(id: "b2", role: "assistant", text: "Watch first crack.", reasoning: "SECRET ALFAMA TRAM REASONING"),
        ]
    )
    try StateStore.saveActiveConversation(convLisbon, to: stateURL)
    try StateStore.saveActiveConversation(convBeam, to: stateURL)

    // 1. Configured bridge search and open with scrollToMessageId.
    let onlineBridge = BridgeProcess()
    let (onlineEvents, onlineSink) = AsyncStream<BridgeEvent>.makeStream()
    let onlineTimeout = Task {
        try? await Task.sleep(for: .seconds(5))
        onlineSink.finish()
    }
    defer { onlineTimeout.cancel() }

    let fixtureNow = try #require(StateStore.parseTimestamp("2026-04-03T10:00:00Z"))
    onlineBridge.start(options: ChatClientOptions(
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { fixtureNow }
    )) { onlineSink.yield($0) }

    var onlineIter = onlineEvents.makeAsyncIterator()
    let initialOnline = try #require(await onlineIter.next())
    #expect(initialOnline.type == "ready")

    onlineBridge.send(["type": "listHistory", "query": "alfama tram"])
    let searchEvent = try #require(await onlineIter.next())
    #expect(searchEvent.type == "history")
    #expect(searchEvent.query == "alfama tram")
    #expect(searchEvent.history?.map(\.id) == ["conv-lisbon"])
    #expect(searchEvent.history?.first?.firstMatchingMessageId == "m3")
    #expect(searchEvent.history?.first?.previewMatchRanges.isEmpty == false)

    onlineBridge.send(["type": "openConversation", "conversationId": "conv-lisbon", "scrollToMessageId": "m3"])
    let openedOnline = try #require(await onlineIter.next())
    #expect(openedOnline.type == "ready")
    #expect(openedOnline.conversationId == "conv-lisbon")
    #expect(openedOnline.scrollToMessageId == "m3")

    await withCheckedContinuation { cont in
        onlineBridge.close { cont.resume() }
    }

    // 2. Unconfigured bridge search and open with scrollToMessageId.
    try OpenRouterClient.saveConfig(key: "", to: configURL)
    let unconfiguredBridge = BridgeProcess()
    let (unconfiguredEvents, unconfiguredSink) = AsyncStream<BridgeEvent>.makeStream()
    let unconfiguredTimeout = Task {
        try? await Task.sleep(for: .seconds(5))
        unconfiguredSink.finish()
    }
    defer { unconfiguredTimeout.cancel() }

    unconfiguredBridge.start(options: ChatClientOptions(
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { fixtureNow }
    )) { unconfiguredSink.yield($0) }

    var unconfiguredIter = unconfiguredEvents.makeAsyncIterator()
    let initialUnconfigured = try #require(await unconfiguredIter.next())
    #expect(initialUnconfigured.type == "unconfigured")

    unconfiguredBridge.send(["type": "listHistory", "query": "alfama"])
    let unconfiguredSearch = try #require(await unconfiguredIter.next())
    #expect(unconfiguredSearch.type == "history")
    #expect(unconfiguredSearch.query == "alfama")
    #expect(unconfiguredSearch.history?.map(\.id) == ["conv-lisbon"])

    unconfiguredBridge.send(["type": "openConversation", "conversationId": "conv-lisbon", "scrollToMessageId": "m3"])
    let openedUnconfigured = try #require(await unconfiguredIter.next())
    #expect(openedUnconfigured.type == "unconfigured")
    #expect(openedUnconfigured.conversationId == "conv-lisbon")
    #expect(openedUnconfigured.scrollToMessageId == "m3")

    await withCheckedContinuation { cont in
        unconfiguredBridge.close { cont.resume() }
    }
}

@MainActor
@Test func chatStoreSearchesClearsClosesWithEscAndScrollsToMatchIncludingActiveConversation() async throws {
    let backend = RecordingHistoryBackend()
    let store = ChatStore { backend }
    store.shouldFocusComposer = { true }

    store.connect()
    let models = [ChatModel(model: "anthropic/claude-sonnet-4.6", displayName: "Claude Sonnet 4.6")]
    let activeMessages = [
        ChatMessage(id: "a-m1", role: "user", text: "Plan Lisbon"),
        ChatMessage(id: "a-m2", role: "assistant", text: "Ride Tram 28 through Alfama."),
        ChatMessage(id: "a-m3", role: "assistant", text: "Enjoy coastal seafood."),
    ]
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: activeMessages,
        models: models,
        model: "gpt-6-luna"
    ))
    try await waitForHistoryCondition { store.session.phase == .ready }
    store.draft = "Unsent draft for active chat"

    // Opening History bumps historyFocusToken and clears any prior query.
    let initialHistoryFocus = store.historyFocusToken
    store.openHistory()
    #expect(store.showingHistory)
    #expect(store.historyQuery.isEmpty)
    #expect(store.historyFocusToken == initialHistoryFocus + 1)
    #expect(backend.commands.last == ["type": "listHistory"])

    // Typing a query dispatches listHistory with query and ignores stale responses for earlier queries.
    store.updateHistoryQuery("alf")
    #expect(backend.commands.last == ["type": "listHistory", "query": "alf"])
    store.updateHistoryQuery("alfama")
    #expect(backend.commands.last == ["type": "listHistory", "query": "alfama"])

    let staleEntry = HistoryEntry(id: "conv-stale", title: "Stale", updatedAt: "2026-04-01T10:00:00.000Z", preview: "Alf", model: "gpt-6-luna", messageCount: 1)
    let matchedActive = HistoryEntry(
        id: "conv-a",
        title: "Plan Lisbon",
        updatedAt: "2026-04-02T10:00:00.000Z",
        preview: "Ride Tram 28 through Alfama.",
        model: "gpt-6-luna",
        messageCount: 3,
        previewMatchRanges: [HistoryMatchRange(start: 21, end: 27)],
        firstMatchingMessageId: "a-m2"
    )
    backend.emit(BridgeEvent(type: "history", history: [staleEntry], query: "alf"))
    backend.emit(BridgeEvent(type: "history", history: [matchedActive], query: "alfama"))
    try await waitForHistoryCondition { store.historyEntries == [matchedActive] }
    #expect(store.historyEntries.map(\.id) == ["conv-a"])

    // Pressing Esc (closeHistory) while query text is present immediately closes History in one action,
    // clears historyQuery, keeps the active conversation & draft intact, and refocuses composer.
    let composerFocusBeforeEsc = store.focusToken
    store.closeHistory()
    #expect(!store.showingHistory)
    #expect(store.historyQuery.isEmpty)
    #expect(store.session.conversationId == "conv-a")
    #expect(store.draft == "Unsent draft for active chat")
    #expect(store.focusToken == composerFocusBeforeEsc + 1)

    // Reopen History, type a query, then clear with inline × (clearHistoryQuery) -> stays in History and keeps search focused.
    store.openHistory()
    store.updateHistoryQuery("alfama")
    let focusBeforeClear = store.historyFocusToken
    store.clearHistoryQuery()
    #expect(store.showingHistory)
    #expect(store.historyQuery.isEmpty)
    #expect(store.historyFocusToken == focusBeforeClear + 1)
    #expect(backend.commands.last == ["type": "listHistory"])

    // Search again and re-select the CURRENTLY ACTIVE conversation from a non-empty query ->
    // closes History, preserves its draft, sends scrollToMessageId, and updates session.scrollTargetMessageId!
    store.updateHistoryQuery("alfama")
    backend.emit(BridgeEvent(type: "history", history: [matchedActive], query: "alfama"))
    try await waitForHistoryCondition { store.historyEntries == [matchedActive] }
    let transcriptBeforeReselect = store.session.transcriptID
    store.openSelectedHistoryConversation()
    #expect(!store.showingHistory)
    #expect(store.historyQuery.isEmpty)
    #expect(store.draft == "Unsent draft for active chat")
    #expect(backend.commands.last == ["type": "openConversation", "conversationId": "conv-a", "scrollToMessageId": "a-m2"])
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: activeMessages,
        models: models,
        model: "gpt-6-luna",
        scrollToMessageId: "a-m2"
    ))
    try await waitForHistoryCondition { store.session.transcriptID != transcriptBeforeReselect }
    #expect(store.session.scrollTargetMessageId == "a-m2")

    // Opening a conversation when the search bar is empty omits scrollToMessageId and scrolls to bottom.
    let emptyQueryEntry = HistoryEntry(id: "conv-b", title: "Other chat", updatedAt: "2026-04-01T10:00:00.000Z", preview: "Latest", model: "gpt-6-luna", messageCount: 1)
    store.openHistory()
    backend.emit(BridgeEvent(type: "history", history: [emptyQueryEntry], query: ""))
    try await waitForHistoryCondition { store.historyEntries == [emptyQueryEntry] }
    store.openSelectedHistoryConversation()
    #expect(backend.commands.last == ["type": "openConversation", "conversationId": "conv-b"])
    #expect(store.followBottom)
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-b",
        messages: [ChatMessage(id: "b-m1", role: "user", text: "Latest")],
        models: models,
        model: "gpt-6-luna"
    ))
    try await waitForHistoryCondition { store.session.conversationId == "conv-b" }
    #expect(store.session.scrollTargetMessageId == nil)

    store.stop()
}

@MainActor
@Test func chatStoreClearsScrollTargetWhenAbandoningHistory() async throws {
    let backend = RecordingHistoryBackend()
    let store = ChatStore { backend }
    store.connect()

    let models = [ChatModel(model: "anthropic/claude-sonnet-4.6", displayName: "Claude Sonnet 4.6")]
    let messages = [
        ChatMessage(id: "m1", role: "user", text: "Plan Lisbon"),
        ChatMessage(id: "m2", role: "assistant", text: "Ride Tram 28 through Alfama."),
        ChatMessage(id: "m3", role: "assistant", text: "Enjoy coastal seafood."),
    ]
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: messages,
        models: models,
        model: "gpt-6-luna",
        scrollToMessageId: "m2"
    ))
    try await waitForHistoryCondition { store.session.scrollTargetMessageId == "m2" }

    // Opening and abandoning History must not leave a stale scrollTargetMessageId
    // that would re-jump the remounted transcript back to the old search hit.
    store.openHistory()
    #expect(store.showingHistory)
    #expect(store.session.scrollTargetMessageId == nil)

    store.closeHistory()
    #expect(!store.showingHistory)
    #expect(store.session.scrollTargetMessageId == nil)

    // Consuming a scroll target (as transcript .task does) returns it once and clears it.
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: messages,
        models: models,
        model: "gpt-6-luna",
        scrollToMessageId: "m2"
    ))
    try await waitForHistoryCondition { store.session.scrollTargetMessageId == "m2" }
    #expect(store.consumeScrollTarget() == "m2")
    #expect(store.session.scrollTargetMessageId == nil)
    #expect(store.consumeScrollTarget() == nil)

    // Clearing explicitly (as clicking Latest does) clears it without requiring a History round-trip.
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: messages,
        models: models,
        model: "gpt-6-luna",
        scrollToMessageId: "m1"
    ))
    try await waitForHistoryCondition { store.session.scrollTargetMessageId == "m1" }
    store.clearScrollTarget()
    #expect(store.session.scrollTargetMessageId == nil)

    // Abandoning History via panel hide() also keeps scrollTargetMessageId cleared.
    backend.emit(BridgeEvent(
        type: "ready",
        conversationId: "conv-a",
        messages: messages,
        models: models,
        model: "gpt-6-luna",
        scrollToMessageId: "m2"
    ))
    try await waitForHistoryCondition { store.session.scrollTargetMessageId == "m2" }
    store.openHistory()
    store.hide()
    #expect(!store.showingHistory)
    #expect(store.session.scrollTargetMessageId == nil)

    store.stop()
}

@MainActor
private final class MinimalWindowWorkspace: WindowWorkspace {
    private(set) var isPanelVisible = false
    var isPanelOnActiveSpace: Bool { isPanelVisible }
    private(set) var isPanelKey = false
    var panelFrame = CGRect(x: 100, y: 100, width: 790, height: 740)
    var displays: [DisplayBounds] = [DisplayBounds(id: "main", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 64, width: 1440, height: 811))]
    var activeDisplay: DisplayBounds? { displays.first }
    var now: TimeInterval = 1
    var onEvent: ((WindowWorkspaceEvent) -> Void)?

    func orderOutPanel() { isPanelVisible = false; isPanelKey = false }
    func setPanelFrame(_ frame: CGRect) { panelFrame = frame }
    func orderFrontAndMakePanelKey() { isPanelVisible = true; isPanelKey = true }
    func isSecondaryWindowVisible(_ window: SecondaryWindow) -> Bool { false }
    func isSecondaryWindowOnActiveSpace(_ window: SecondaryWindow) -> Bool { false }
    func orderOutSecondaryWindow(_ window: SecondaryWindow) {}
    func orderFrontAndMakeSecondaryWindowKey(_ window: SecondaryWindow) {}
    func activateApp() {}
    func focusComposer() {}
    func stopObserving() { onEvent = nil }
}
