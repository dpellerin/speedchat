import AppKit
import ChatCore
import Foundation
import SwiftUI
import Testing
@testable import SpeedChat

@MainActor
@Test func settingsAndHistoryConfirmationCopyHaveNoCodexOrOpenAIReferences() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("prefs-copy-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let configURL = root.appendingPathComponent("openrouter.json")

    let suiteName = "speedchat.copy.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let prefs = Preferences(defaults: defaults, configURL: configURL)
    #expect(!prefs.openRouterStatus.localizedCaseInsensitiveContains("OpenAI"))
    #expect(!prefs.openRouterStatus.localizedCaseInsensitiveContains("alongside"))
    #expect(prefs.openRouterStatus.localizedCaseInsensitiveContains("OpenRouter"))

    let shortenMessage = HistoryConfirmation.shortenRetention(
        target: .days7,
        previous: .days30,
        affectedCount: 2
    ).message
    #expect(shortenMessage.contains("permanently delete 2 saved conversations from SpeedChat."))
    #expect(!shortenMessage.localizedCaseInsensitiveContains("Codex"))

    let clearAllMessage = HistoryConfirmation.clearAll(affectedCount: 3).message
    #expect(clearAllMessage.contains("permanently delete all 3 saved conversations from SpeedChat."))
    #expect(!clearAllMessage.localizedCaseInsensitiveContains("Codex"))

    let singleDeleteMessage = PanelView.deleteConversationMessage(for: "Orchard hours")
    #expect(singleDeleteMessage == "“Orchard hours” will be permanently deleted from SpeedChat.")
    #expect(!singleDeleteMessage.localizedCaseInsensitiveContains("Codex"))
}

@MainActor
private func findOpenSettingsButtons(in view: NSView) -> [OpenSettingsNSButton] {
    var found = [OpenSettingsNSButton]()
    if let button = view as? OpenSettingsNSButton {
        found.append(button)
    }
    for sub in view.subviews {
        found += findOpenSettingsButtons(in: sub)
    }
    return found
}

@MainActor
@Test func unconfiguredEmptyPanelShowsInlineSetupPromptWithOpenSettingsButtonAndFlatModelLabel() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("panel-unconfigured-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = ChatStore()
    store.fixtureMode = true
    let prefs = Preferences(configURL: root.appendingPathComponent("openrouter.json"))
    let scroll = TranscriptScroll()
    var settingsOpenedCount = 0

    let hosting = NSHostingView(rootView: PanelView(
        store: store,
        preferences: prefs,
        scroll: scroll,
        settings: { settingsOpenedCount += 1 },
        dismiss: {}
    ))
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 790, height: 740),
        styleMask: [.titled, .closable],
        backing: .buffered,
        defer: false
    )
    window.contentView = hosting
    defer { window.orderOut(nil) }

    store.receive(BridgeEvent(
        type: "unconfigured",
        conversationId: nil,
        messages: [],
        models: [],
        model: "",
        notice: ChatSession.unconfiguredNotice
    ))
    hosting.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    hosting.layoutSubtreeIfNeeded()

    #expect(store.session.phase == .unconfigured)
    #expect(!store.session.canSend)
    #expect(store.session.canOpenHistory)

    let buttons = findOpenSettingsButtons(in: hosting)
    let openSettingsButton = try #require(buttons.first)
    #expect(openSettingsButton.title == "Open Settings…")
    #expect(openSettingsButton.accessibilityIdentifier() == "speedchat-open-settings-button")
    openSettingsButton.performClick(nil)
    #expect(settingsOpenedCount == 1)

    // Transition to Ready via modelsUpdated removes the inline setup prompt and exposes the selected model label cleanly.
    let models = [
        ChatModel(model: "deepseek/deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash"),
        ChatModel(model: "qwen/qwen3.8-flash", displayName: "Qwen 3.8 Flash"),
    ]
    store.receive(BridgeEvent(type: "modelsUpdated", models: models, model: "deepseek/deepseek-v4.1-flash"))
    let readyHosting = NSHostingView(rootView: PanelView(
        store: store,
        preferences: prefs,
        scroll: scroll,
        settings: { settingsOpenedCount += 1 },
        dismiss: {}
    ))
    window.contentView = readyHosting
    readyHosting.layoutSubtreeIfNeeded()

    #expect(store.session.phase == .ready)
    #expect(store.session.canSend)
    #expect(findOpenSettingsButtons(in: readyHosting).isEmpty)
    #expect(PanelView.headerModelLabel(for: store.session) == "DeepSeek V4.1 Flash")
    #expect(!PanelView.headerModelLabel(for: store.session).contains("routed"))
}

@MainActor
@Test func savingApiKeyInSettingsTransitionsUnconfiguredStoreDirectlyToReadyWithoutRestart() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("settings-ready-" + UUID().uuidString)
    let stateDir = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let configURL = stateDir.appendingPathComponent("openrouter.json")
    let stateURL = stateDir.appendingPathComponent("state.json")

    let suiteName = "speedchat.ready.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let prefs = Preferences(defaults: defaults, configURL: configURL)
    let store = ChatStore()
    store.stateURL = stateURL
    store.environment = ["SPEEDCHAT_STATE_DIR": stateDir.path]
    prefs.reloadConfig = { [weak store] in
        store?.reloadConfig()
    }

    store.connect()
    defer { store.stop() }

    try await waitForHistoryCondition { store.session.phase == .unconfigured }
    #expect(!store.session.canSend)
    #expect(store.session.canOpenHistory)
    #expect(store.coldStarts == 1)

    prefs.openRouterKey = "sk-or-v1-live-test"
    prefs.saveOpenRouter()

    try await waitForHistoryCondition { store.session.phase == .ready }
    #expect(store.session.canSend)
    #expect(store.session.models == OpenRouterClient.defaultModels)
    #expect(store.session.selectedModel == OpenRouterClient.defaultModels[0].model)
    #expect(store.coldStarts == 1)
}

