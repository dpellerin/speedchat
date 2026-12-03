import Foundation
import Testing
@testable import ChatCore

private func makeTempStateDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func writeJSON(_ object: [String: Any], to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url)
}

private func readJSONObject(at url: URL) throws -> [String: Any] {
    let data = try Data(contentsOf: url)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Test func savingConversationOmitsCodexFieldsAndLegacyOpenRouterJSONDecodesIntact() throws {
    let dir = try makeTempStateDir("ticket30-codex-fields")
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let conversationsDir = StateStore.conversationsDirectory(stateURL: stateURL, env: [:])
    let attachmentsDir = dir.appendingPathComponent("attachments", isDirectory: true)

    // 1. Seed an existing OpenRouter saved conversation on disk with legacy Codex fields and an attachment file.
    let legacyOpenRouterId = "or-legacy-1"
    let legacyConvURL = conversationsDir.appendingPathComponent("\(legacyOpenRouterId).json")
    try writeJSON([
        "id": legacyOpenRouterId,
        "title": "Beam architecture notes",
        "createdAt": "2026-04-01T10:00:00Z",
        "updatedAt": "2026-04-02T12:00:00Z",
        "model": "anthropic/claude-sonnet-4.6",
        "threadId": "legacy-codex-thread-99",
        "codexSyncedCount": 2,
        "needsLegacyHistory": true,
        "lastCodexSend": [
            "threadId": "legacy-codex-thread-99",
            "clientId": "u1",
            "userMessageId": "u1",
            "wireText": "Explain Beam reasoning",
            "delivery": "unconfirmed",
        ],
        "messages": [
            ["id": "u1", "role": "user", "text": "Explain Beam reasoning"],
            ["id": "a1", "role": "assistant", "text": "Beam preserves private reasoning.", "reasoning": "private-thought"],
        ],
    ], to: legacyConvURL)

    let legacyAttachmentDir = attachmentsDir.appendingPathComponent(legacyOpenRouterId, isDirectory: true)
    try FileManager.default.createDirectory(at: legacyAttachmentDir, withIntermediateDirectories: true)
    let legacyAttachmentFile = legacyAttachmentDir.appendingPathComponent("img-1.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: legacyAttachmentFile)

    let loaded = try #require(StateStore.loadConversation(id: legacyOpenRouterId, stateURL: stateURL, env: [:]))
    #expect(loaded.id == legacyOpenRouterId)
    #expect(loaded.model == "anthropic/claude-sonnet-4.6")
    #expect(loaded.messages == [
        ChatMessage(id: "u1", role: "user", text: "Explain Beam reasoning"),
        ChatMessage(id: "a1", role: "assistant", text: "Beam preserves private reasoning.", reasoning: "private-thought"),
    ])
    #expect(FileManager.default.fileExists(atPath: legacyAttachmentFile.path))

    // 2. Saving a conversation must NOT write any Codex-specific fields to either the conversation file or state.json.
    try StateStore.save(
        threadId: "should-not-be-written",
        model: "anthropic/claude-sonnet-4.6",
        to: stateURL,
        messages: [
            ChatMessage(id: "u2", role: "user", text: "Fresh OpenRouter turn"),
            ChatMessage(id: "a2", role: "assistant", text: "Saved cleanly."),
        ],
        codexSyncedCount: 2,
        env: [:]
    )

    let stateJSON = try readJSONObject(at: stateURL)
    let savedId = try #require(stateJSON["activeConversationId"] as? String)
    #expect(stateJSON["threadId"] == nil)
    #expect(stateJSON["codexSyncedCount"] == nil)
    #expect(stateJSON["lastCodexSend"] == nil)
    #expect(stateJSON["needsLegacyHistory"] == nil)

    let savedConvURL = conversationsDir.appendingPathComponent("\(savedId).json")
    let convJSON = try readJSONObject(at: savedConvURL)
    #expect(convJSON["threadId"] == nil)
    #expect(convJSON["codexSyncedCount"] == nil)
    #expect(convJSON["lastCodexSend"] == nil)
    #expect(convJSON["needsLegacyHistory"] == nil)

    // 3. The newly saved conversation (with no threadId on disk) reloads cleanly via both load() and loadConversations().
    let reloadedState = try #require(StateStore.load(from: stateURL, env: [:]))
    #expect(reloadedState.conversationId == savedId)
    #expect(reloadedState.model == "anthropic/claude-sonnet-4.6")
    #expect(reloadedState.messages?.map(\.text) == ["Fresh OpenRouter turn", "Saved cleanly."])

    let allSaved = StateStore.loadConversations(stateURL: stateURL, env: [:])
    #expect(Set(allSaved.map(\.id)) == Set([legacyOpenRouterId, savedId]))
}

@Test func loadDeletesLegacyOpenAIConversationsAndAttachmentFoldersWhilePreservingOpenRouter() throws {
    let dir = try makeTempStateDir("ticket30-mixed-cleanup")
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let conversationsDir = StateStore.conversationsDirectory(stateURL: stateURL, env: [:])
    let attachmentsDir = dir.appendingPathComponent("attachments", isDirectory: true)

    let openAIId = "legacy-openai-1"
    let openRouterId = "keep-openrouter-1"

    // Legacy OpenAI conversation (model has no "/") + its attachment folder.
    let openAIConvURL = conversationsDir.appendingPathComponent("\(openAIId).json")
    try writeJSON([
        "id": openAIId,
        "title": "Old Codex chat",
        "createdAt": "2026-04-01T08:00:00Z",
        "updatedAt": "2026-04-01T09:00:00Z",
        "model": "gpt-6-luna",
        "threadId": "codex-thread-1",
        "codexSyncedCount": 2,
        "messages": [
            ["id": "u1", "role": "user", "text": "Hello Codex"],
            ["id": "a1", "role": "assistant", "text": "Hello from Codex"],
        ],
    ], to: openAIConvURL)
    let openAIAttachmentDir = attachmentsDir.appendingPathComponent(openAIId, isDirectory: true)
    try FileManager.default.createDirectory(at: openAIAttachmentDir, withIntermediateDirectories: true)
    try Data([0x01, 0x02]).write(to: openAIAttachmentDir.appendingPathComponent("old.png"))

    // OpenRouter conversation (model contains "/") with legacy Codex fields + its attachment folder.
    let openRouterConvURL = conversationsDir.appendingPathComponent("\(openRouterId).json")
    try writeJSON([
        "id": openRouterId,
        "title": "Keep OpenRouter chat",
        "createdAt": "2026-04-02T08:00:00Z",
        "updatedAt": "2026-04-02T09:00:00Z",
        "model": "openai/gpt-4o",
        "threadId": "openrouter-legacy-thread",
        "codexSyncedCount": 0,
        "messages": [
            ["id": "u2", "role": "user", "text": "Analyze this chart"],
            ["id": "a2", "role": "assistant", "text": "Revenue is up 20%."],
        ],
    ], to: openRouterConvURL)
    let openRouterAttachmentDir = attachmentsDir.appendingPathComponent(openRouterId, isDirectory: true)
    try FileManager.default.createDirectory(at: openRouterAttachmentDir, withIntermediateDirectories: true)
    let keepAttachmentFile = openRouterAttachmentDir.appendingPathComponent("chart.png")
    try Data([0x89, 0x50, 0x4E, 0x47]).write(to: keepAttachmentFile)

    // Active state points to the legacy OpenAI conversation.
    try writeJSON([
        "version": 4,
        "activeConversationId": openAIId,
        "threadId": "codex-thread-1",
        "model": "gpt-6-luna",
        "updatedAt": "2026-04-01T09:00:00Z",
    ], to: stateURL)

    // Startup/load should clean up the legacy OpenAI conversation and its attachment directory.
    let loadedState = StateStore.load(from: stateURL, env: [:])
    #expect(loadedState == nil)
    #expect(!FileManager.default.fileExists(atPath: openAIConvURL.path))
    #expect(!FileManager.default.fileExists(atPath: openAIAttachmentDir.path))
    #expect(!FileManager.default.fileExists(atPath: stateURL.path))

    // OpenRouter conversation and its attachments must remain completely intact.
    #expect(FileManager.default.fileExists(atPath: openRouterConvURL.path))
    #expect(FileManager.default.fileExists(atPath: keepAttachmentFile.path))
    let remaining = StateStore.loadConversations(stateURL: stateURL, env: [:])
    #expect(remaining.map(\.id) == [openRouterId])
    #expect(remaining.first?.messages.map(\.text) == ["Analyze this chart", "Revenue is up 20%."])
}

@Test func loadDeletesEmptyOrMissingMessageConversationsAndLegacyV3CodexRecords() throws {
    // 1. Saved conversations with empty or missing messages are deleted along with their attachment directories.
    do {
        let dir = try makeTempStateDir("ticket30-empty-messages")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateURL = dir.appendingPathComponent("state.json")
        let conversationsDir = StateStore.conversationsDirectory(stateURL: stateURL, env: [:])
        let attachmentsDir = StateStore.attachmentsDirectory(stateURL: stateURL, env: [:])

        let emptyId = "empty-msgs-1"
        let missingId = "missing-msgs-1"
        let keepId = "valid-or-1"

        let emptyURL = conversationsDir.appendingPathComponent("\(emptyId).json")
        try writeJSON([
            "id": emptyId,
            "title": "Empty chat",
            "createdAt": "2026-04-01T08:00:00Z",
            "updatedAt": "2026-04-01T08:00:00Z",
            "model": "openai/gpt-4o",
            "messages": [],
        ], to: emptyURL)
        let emptyAttach = attachmentsDir.appendingPathComponent(emptyId, isDirectory: true)
        try FileManager.default.createDirectory(at: emptyAttach, withIntermediateDirectories: true)
        try Data([0x01]).write(to: emptyAttach.appendingPathComponent("orphan.png"))

        let missingURL = conversationsDir.appendingPathComponent("\(missingId).json")
        try writeJSON([
            "id": missingId,
            "title": "Missing messages",
            "createdAt": "2026-04-01T08:00:00Z",
            "updatedAt": "2026-04-01T08:00:00Z",
            "model": "anthropic/claude-sonnet-4.6",
            "threadId": "codex-only-thread",
        ], to: missingURL)
        let missingAttach = attachmentsDir.appendingPathComponent(missingId, isDirectory: true)
        try FileManager.default.createDirectory(at: missingAttach, withIntermediateDirectories: true)
        try Data([0x02]).write(to: missingAttach.appendingPathComponent("orphan2.png"))

        let keepURL = conversationsDir.appendingPathComponent("\(keepId).json")
        try writeJSON([
            "id": keepId,
            "title": "Valid chat",
            "createdAt": "2026-04-02T08:00:00Z",
            "updatedAt": "2026-04-02T08:00:00Z",
            "model": "anthropic/claude-sonnet-4.6",
            "messages": [
                ["id": "u1", "role": "user", "text": "Keep me"],
            ],
        ], to: keepURL)
        let keepAttach = attachmentsDir.appendingPathComponent(keepId, isDirectory: true)
        try FileManager.default.createDirectory(at: keepAttach, withIntermediateDirectories: true)
        let keepFile = keepAttach.appendingPathComponent("keep.png")
        try Data([0x03]).write(to: keepFile)

        let conversations = StateStore.loadConversations(stateURL: stateURL, env: [:])
        #expect(conversations.map(\.id) == [keepId])
        #expect(!FileManager.default.fileExists(atPath: emptyURL.path))
        #expect(!FileManager.default.fileExists(atPath: emptyAttach.path))
        #expect(!FileManager.default.fileExists(atPath: missingURL.path))
        #expect(!FileManager.default.fileExists(atPath: missingAttach.path))
        #expect(FileManager.default.fileExists(atPath: keepURL.path))
        #expect(FileManager.default.fileExists(atPath: keepFile.path))
    }

    // 2. Legacy v3 state with non-OpenRouter model is deleted on load.
    do {
        let dir = try makeTempStateDir("ticket30-v3-openai")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateURL = dir.appendingPathComponent("state.json")
        try writeJSON([
            "version": 3,
            "threadId": "codex-v3-thread",
            "model": "gpt-6-luna",
            "updatedAt": "2026-04-01T10:00:00Z",
            "messages": [
                ["id": "u1", "role": "user", "text": "Old OpenAI message"],
            ],
        ], to: stateURL)

        #expect(StateStore.load(from: stateURL, env: [:]) == nil)
        #expect(!FileManager.default.fileExists(atPath: stateURL.path))
        #expect(StateStore.loadConversations(stateURL: stateURL, env: [:]).isEmpty)
    }

    // 3. Legacy v3 Codex-only record (missing messages) is deleted on load.
    do {
        let dir = try makeTempStateDir("ticket30-v3-missing-messages")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateURL = dir.appendingPathComponent("state.json")
        try writeJSON([
            "version": 3,
            "threadId": "codex-v3-backfill",
            "model": "anthropic/claude-sonnet-4.6",
            "updatedAt": "2026-04-01T10:00:00Z",
        ], to: stateURL)

        #expect(StateStore.load(from: stateURL, env: [:]) == nil)
        #expect(!FileManager.default.fileExists(atPath: stateURL.path))
        #expect(StateStore.loadConversations(stateURL: stateURL, env: [:]).isEmpty)
    }

    // 4. Legacy v3 OpenRouter record with messages migrates without Codex fields.
    do {
        let dir = try makeTempStateDir("ticket30-v3-openrouter")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stateURL = dir.appendingPathComponent("state.json")
        try writeJSON([
            "version": 3,
            "threadId": "legacy-thread",
            "codexSyncedCount": 2,
            "model": "anthropic/claude-sonnet-4.6",
            "updatedAt": "2026-04-01T10:00:00Z",
            "messages": [
                ["id": "u1", "role": "user", "text": "Summarize the Odyssey"],
                ["id": "a1", "role": "assistant", "text": "Odysseus sails home.", "reasoning": "beam-note"],
            ],
        ], to: stateURL)

        let loaded = try #require(StateStore.load(from: stateURL, env: [:]))
        let migratedId = try #require(loaded.conversationId)
        #expect(loaded.model == "anthropic/claude-sonnet-4.6")
        #expect(loaded.messages == [
            ChatMessage(id: "u1", role: "user", text: "Summarize the Odyssey"),
            ChatMessage(id: "a1", role: "assistant", text: "Odysseus sails home.", reasoning: "beam-note"),
        ])

        let stateJSON = try readJSONObject(at: stateURL)
        #expect(stateJSON["threadId"] == nil)
        #expect(stateJSON["needsLegacyHistory"] == nil)

        let convURL = StateStore.conversationsDirectory(stateURL: stateURL, env: [:])
            .appendingPathComponent("\(migratedId).json")
        let convJSON = try readJSONObject(at: convURL)
        #expect(convJSON["threadId"] == nil)
        #expect(convJSON["codexSyncedCount"] == nil)
        #expect(convJSON["lastCodexSend"] == nil)
    }
}

@Test func clientStartupCleansUpLegacyOpenAIConversationsAndPreservesOpenRouterHistory() async throws {
    let dir = try makeTempStateDir("ticket30-client-startup")
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let configURL = dir.appendingPathComponent("openrouter.json")
    let routerModel = OpenRouterClient.defaultModels[0].model
    try OpenRouterClient.saveConfig(key: "test-or-key", to: configURL)

    let conversationsDir = StateStore.conversationsDirectory(stateURL: stateURL, env: [:])
    let attachmentsDir = StateStore.attachmentsDirectory(stateURL: stateURL, env: [:])

    let legacyId = "codex-old"
    let keepId = "openrouter-keep"

    try writeJSON([
        "id": legacyId,
        "title": "Legacy OpenAI chat",
        "createdAt": "2026-04-01T08:00:00Z",
        "updatedAt": "2026-04-01T09:00:00Z",
        "model": "gpt-6-luna",
        "threadId": "codex-thread-old",
        "messages": [
            ["id": "u1", "role": "user", "text": "Legacy prompt"],
        ],
    ], to: conversationsDir.appendingPathComponent("\(legacyId).json"))
    let legacyAttach = attachmentsDir.appendingPathComponent(legacyId, isDirectory: true)
    try FileManager.default.createDirectory(at: legacyAttach, withIntermediateDirectories: true)
    try Data([0x01]).write(to: legacyAttach.appendingPathComponent("old.png"))

    try writeJSON([
        "id": keepId,
        "title": "OpenRouter chat",
        "createdAt": "2026-04-02T08:00:00Z",
        "updatedAt": "2026-04-02T09:00:00Z",
        "model": routerModel,
        "threadId": "old-thread-id",
        "codexSyncedCount": 1,
        "messages": [
            ["id": "u2", "role": "user", "text": "OpenRouter prompt"],
            ["id": "a2", "role": "assistant", "text": "OpenRouter reply"],
        ],
    ], to: conversationsDir.appendingPathComponent("\(keepId).json"))
    let keepAttach = attachmentsDir.appendingPathComponent(keepId, isDirectory: true)
    try FileManager.default.createDirectory(at: keepAttach, withIntermediateDirectories: true)
    let keepFile = keepAttach.appendingPathComponent("keep.png")
    try Data([0x02]).write(to: keepFile)

    try writeJSON([
        "version": 4,
        "activeConversationId": keepId,
        "threadId": "old-thread-id",
        "model": routerModel,
        "updatedAt": "2026-04-02T09:00:00Z",
    ], to: stateURL)

    let fixtureNow = try #require(StateStore.parseTimestamp("2026-04-03T10:00:00Z"))
    let options = ChatClientOptions(
        openRouterConfigURL: configURL,
        stateURL: stateURL,
        env: [:],
        now: { fixtureNow }
    )
    let rpc = FakeCodexTransport()
    rpc.failStart = true
    let client = ChatClient(rpc: rpc, options: options)
    let ready = try await client.connect()

    #expect(ready.conversationId == keepId)
    #expect(ready.messages.map(\.text) == ["OpenRouter prompt", "OpenRouter reply"])
    #expect(client.savedConversations().map(\.id) == [keepId])
    #expect(client.listHistory().map(\.id) == [keepId])
    #expect(!FileManager.default.fileExists(atPath: conversationsDir.appendingPathComponent("\(legacyId).json").path))
    #expect(!FileManager.default.fileExists(atPath: legacyAttach.path))
    #expect(FileManager.default.fileExists(atPath: keepFile.path))

    await client.close()
}


