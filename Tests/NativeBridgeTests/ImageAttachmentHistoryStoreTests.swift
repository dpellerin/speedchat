import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ChatCore
@testable import SpeedChat

private func makeHistoryTestPNG(width: Int = 32, height: Int = 24) throws -> Data {
    let bytesPerRow = width * 4
    var pixels = [UInt8](repeating: 200, count: bytesPerRow * height)
    let ctx = try #require(CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    let image = try #require(ctx.makeImage())
    let data = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    #expect(CGImageDestinationFinalize(dest))
    return data as Data
}

private func seedConversationWithAttachment(
    id: String,
    text: String,
    updatedAt: String,
    stateURL: URL
) throws -> URL {
    let png = try makeHistoryTestPNG()
    let draft = try ImageAttachmentNormalizer.normalize(data: png, id: "att-\(id)")
    let meta = try StateStore.saveAttachment(draft, conversationId: id, stateURL: stateURL, env: [:])
    let messages = [ChatMessage(id: "u-\(id)", role: "user", text: text, attachments: [meta])]
    let conv = SavedConversation(
        id: id,
        title: StateStore.derivedTitle(from: messages),
        createdAt: updatedAt,
        updatedAt: updatedAt,
        model: "openai/gpt-4.1-mini",
        messages: messages
    )
    try StateStore.saveActiveConversation(conv, to: stateURL)
    return try #require(StateStore.attachmentURL(conversationId: id, attachment: meta, stateURL: stateURL, env: [:]))
        .deletingLastPathComponent()
}

@Test @MainActor func bridgeAndStoreDeleteSingleConversationRemovesDiskAttachmentsAndClearsStagedDraftImages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("store-img-delete-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let stateURL = root.appendingPathComponent("state.json")
    let configURL = root.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )
    let now = try #require(StateStore.parseTimestamp("2026-05-15T10:00:00.000Z"))
    let dirA = try seedConversationWithAttachment(id: "conv-a", text: "", updatedAt: "2026-05-13T10:00:00.000Z", stateURL: stateURL)
    let dirB = try seedConversationWithAttachment(id: "conv-b", text: "", updatedAt: "2026-05-14T10:00:00.000Z", stateURL: stateURL)

    let store = ChatStore(makeBridge: { BridgeProcess() })
    store.stateURL = stateURL
    store.environment = ["SPEEDCHAT_STATE_DIR": root.path, "SPEEDCHAT_OPENROUTER_KEY": "sk-or-test"]
    store.now = { now }
    store.connect()
    defer { store.stop() }

    try await waitForHistoryCondition { store.session.conversationId == "conv-b" && store.session.canSend }

    // Stage draft image on conv-b, switch to conv-a, stage draft image on conv-a, switch back to conv-b.
    let png = try makeHistoryTestPNG()
    store.attachImageData([png])
    #expect(store.draftAttachments.count == 1)
    let draftB = store.draftAttachments

    store.openHistory()
    try await waitForHistoryCondition { store.historyEntries.count == 2 }
    #expect(store.historyEntries.map(\.title) == ["Image", "Image"])
    #expect(store.historyEntries.map(\.preview) == ["Image", "Image"])

    store.openHistoryConversation(id: "conv-a")
    try await waitForHistoryCondition { store.session.conversationId == "conv-a" }
    store.attachImageData([png, png])
    #expect(store.draftAttachments.count == 2)

    store.openHistoryConversation(id: "conv-b")
    try await waitForHistoryCondition { store.session.conversationId == "conv-b" }
    #expect(store.draftAttachments == draftB)

    // Delete non-active conv-a: removes dirA on disk, keeps dirB and active draftB intact.
    store.openHistory()
    try await waitForHistoryCondition { store.historyEntries.map(\.id) == ["conv-b", "conv-a"] }
    let entryA = try #require(store.historyEntries.first { $0.id == "conv-a" })
    store.requestDeleteHistoryConversation(entryA)
    store.confirmDeleteHistoryConversation()
    try await waitForHistoryCondition { store.historyEntries.map(\.id) == ["conv-b"] }
    #expect(!FileManager.default.fileExists(atPath: dirA.path))
    #expect(FileManager.default.fileExists(atPath: dirB.path))
    #expect(store.draftAttachments == draftB)

    // If a conversation with the same id were reopened later, conv-a's old draft images must not linger.
    store.openHistoryConversation(id: "conv-a")
    #expect(store.draftAttachments.isEmpty)

    // Delete active conv-b: removes dirB on disk and clears active staged draft images.
    store.openHistoryConversation(id: "conv-b")
    try await waitForHistoryCondition { store.session.conversationId == "conv-b" }
    store.attachImageData([png])
    #expect(store.draftAttachments.count == 1)

    store.openHistory()
    try await waitForHistoryCondition { store.historyEntries.map(\.id) == ["conv-b"] }
    let entryB = try #require(store.historyEntries.first { $0.id == "conv-b" })
    store.requestDeleteHistoryConversation(entryB)
    store.confirmDeleteHistoryConversation()
    try await waitForHistoryCondition { store.historyEntries.isEmpty && store.session.conversationId == nil }
    #expect(!FileManager.default.fileExists(atPath: dirB.path))
    #expect(store.draftAttachments.isEmpty)
}

@Test @MainActor func bridgeAndStoreRetentionPruneRemovesDiskAttachmentsAndClearsPrunedDraftImages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("store-img-prune-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let stateURL = root.appendingPathComponent("state.json")
    let configURL = root.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )
    let now = try #require(StateStore.parseTimestamp("2026-05-15T10:00:00.000Z"))
    let dirOld = try seedConversationWithAttachment(id: "conv-old", text: "Old sketch notes", updatedAt: "2026-04-01T10:00:00.000Z", stateURL: stateURL)
    let dirMid = try seedConversationWithAttachment(id: "conv-mid", text: "Mid sketch notes", updatedAt: "2026-04-30T10:00:00.000Z", stateURL: stateURL)
    let dirFresh = try seedConversationWithAttachment(id: "conv-fresh", text: "Fresh sketch notes", updatedAt: "2026-05-14T10:00:00.000Z", stateURL: stateURL)

    let store = ChatStore(makeBridge: { BridgeProcess() })
    store.stateURL = stateURL
    store.environment = ["SPEEDCHAT_STATE_DIR": root.path, "SPEEDCHAT_OPENROUTER_KEY": "sk-or-test"]
    store.now = { now }
    store.historyRetention = .forever
    store.connect()
    defer { store.stop() }

    try await waitForHistoryCondition { store.session.conversationId == "conv-fresh" && store.session.canSend }

    let png = try makeHistoryTestPNG()
    // Stage distinct draft images on all three conversations.
    store.attachImageData([png])
    let draftFresh = store.draftAttachments

    store.openHistoryConversation(id: "conv-mid")
    try await waitForHistoryCondition { store.session.conversationId == "conv-mid" }
    store.attachImageData([png, png])
    let draftMid = store.draftAttachments

    store.openHistoryConversation(id: "conv-old")
    try await waitForHistoryCondition { store.session.conversationId == "conv-old" }
    store.attachImageData([png, png, png])
    #expect(store.draftAttachments.count == 3)

    // Return to conv-fresh as active and open History with an active search query.
    store.openHistoryConversation(id: "conv-fresh")
    try await waitForHistoryCondition { store.session.conversationId == "conv-fresh" }
    #expect(store.draftAttachments == draftFresh)

    store.openHistory()
    store.updateHistoryQuery("sketch")
    try await waitForHistoryCondition { store.historyEntries.map(\.id) == ["conv-fresh", "conv-mid", "conv-old"] }

    // 1. Shorten to 30 days while searching "sketch": prunes conv-old on disk AND clears conv-old's staged draft images,
    //    while preserving conv-mid and conv-fresh attachment directories and staged draft images.
    store.applyHistoryRetention(.days30)
    try await waitForHistoryCondition { store.historyEntries.map(\.id) == ["conv-fresh", "conv-mid"] }
    #expect(!FileManager.default.fileExists(atPath: dirOld.path))
    #expect(FileManager.default.fileExists(atPath: dirMid.path))
    #expect(FileManager.default.fileExists(atPath: dirFresh.path))
    #expect(store.draftAttachments == draftFresh)

    // Switch to conv-mid: its staged draft images must still be intact.
    store.openHistoryConversation(id: "conv-mid")
    try await waitForHistoryCondition { store.session.conversationId == "conv-mid" }
    #expect(store.draftAttachments == draftMid)

    // 2. Shorten to 7 days while conv-mid is active: prunes active conv-mid on disk, resets to blank New Chat,
    //    clears active draftAttachments, and preserves conv-fresh's attachment dir and staged draft images.
    store.applyHistoryRetention(.days7)
    try await waitForHistoryCondition { store.session.conversationId == nil && store.historyEntries.map(\.id) == ["conv-fresh"] }
    #expect(!FileManager.default.fileExists(atPath: dirMid.path))
    #expect(FileManager.default.fileExists(atPath: dirFresh.path))
    #expect(store.draftAttachments.isEmpty)

    // Switch to conv-fresh: its staged draft images must still be intact.
    store.openHistoryConversation(id: "conv-fresh")
    try await waitForHistoryCondition { store.session.conversationId == "conv-fresh" }
    #expect(store.draftAttachments == draftFresh)

    // Verify conv-old's and conv-mid's staged draft images were evicted from draftsByConversation.
    store.openHistoryConversation(id: "conv-old")
    #expect(store.draftAttachments.isEmpty)
    store.openHistoryConversation(id: "conv-mid")
    #expect(store.draftAttachments.isEmpty)
}

@Test @MainActor func bridgeAndStoreClearAllRemovesAllAndStrayAttachmentsAndClearsStagedDraftImages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("store-img-clearall-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let stateURL = root.appendingPathComponent("state.json")
    let configURL = root.appendingPathComponent("openrouter.json")
    try OpenRouterClient.saveConfig(
        key: "sk-or-test",
        models: [ChatModel(model: "openai/gpt-4.1-mini", displayName: "GPT-4.1 Mini")],
        to: configURL
    )
    let now = try #require(StateStore.parseTimestamp("2026-05-15T10:00:00.000Z"))
    let dirA = try seedConversationWithAttachment(id: "conv-a", text: "", updatedAt: "2026-05-14T10:00:00.000Z", stateURL: stateURL)

    // Create a stray attachment directory with no matching conversation JSON.
    let attachmentsRoot = StateStore.attachmentsDirectory(stateURL: stateURL, env: [:])
    let strayDir = attachmentsRoot.appendingPathComponent("stray-orphan", isDirectory: true)
    try FileManager.default.createDirectory(at: strayDir, withIntermediateDirectories: true)
    try Data("ghost".utf8).write(to: strayDir.appendingPathComponent("ghost.jpg"))

    let store = ChatStore(makeBridge: { BridgeProcess() })
    store.stateURL = stateURL
    store.environment = ["SPEEDCHAT_STATE_DIR": root.path, "SPEEDCHAT_OPENROUTER_KEY": "sk-or-test"]
    store.now = { now }
    store.connect()
    defer { store.stop() }

    try await waitForHistoryCondition { store.session.conversationId == "conv-a" && store.session.canSend }

    // Stage draft images on conv-a, then start a blank New Chat and stage draft images there too!
    let png = try makeHistoryTestPNG()
    store.attachImageData([png])
    #expect(store.draftAttachments.count == 1)

    store.newChat()
    try await waitForHistoryCondition { store.session.conversationId == nil && store.session.canSend }
    store.attachImageData([png, png])
    #expect(store.draftAttachments.count == 2)

    // Clear All while on blank New Chat: must remove dirA, strayDir, AND clear staged draft images!
    store.clearAllHistory()
    try await waitForHistoryCondition {
        !FileManager.default.fileExists(atPath: dirA.path) &&
        !FileManager.default.fileExists(atPath: strayDir.path)
    }
    #expect(store.draftAttachments.isEmpty)
    #expect(store.draft.isEmpty)

    // Verify conv-a's cached draft was also cleared.
    store.openHistoryConversation(id: "conv-a")
    #expect(store.draftAttachments.isEmpty)
}
