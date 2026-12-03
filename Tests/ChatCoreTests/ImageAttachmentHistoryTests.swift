import Foundation
import Testing
@testable import ChatCore

private func makeAttachment(id: String, mediaType: String = "image/jpeg") -> ImageAttachment {
    ImageAttachment(id: id, mediaType: mediaType, width: 120, height: 80, byteSize: 4096)
}

@Test func imageOnlyConversationDerivesFallbackTitleAndLatestMessagePreview() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-history-fallback-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")

    let img1 = makeAttachment(id: "att-1")
    let img2 = makeAttachment(id: "att-2")
    let img3 = makeAttachment(id: "att-3")

    // 1. Single image-only user message -> title "Image", preview "Image".
    try StateStore.save(
        model: "openai/gpt-4.1-mini",
        to: stateURL,
        messages: [ChatMessage(id: "u1", role: "user", text: "", attachments: [img1])],
        env: [:]
    )
    let singleSaved = try #require(StateStore.loadConversations(stateURL: stateURL, env: [:]).first)
    #expect(singleSaved.title == "Image")
    let singleEntry = ConversationHistory.entry(from: singleSaved)
    #expect(singleEntry.title == "Image")
    #expect(singleEntry.preview == "Image")

    // 2. Multiple image-only user message -> title "3 images", preview "3 images".
    let multiMessages = [ChatMessage(id: "u2", role: "user", text: "   \n ", attachments: [img1, img2, img3])]
    #expect(StateStore.derivedTitle(from: multiMessages) == "3 images")
    #expect(ConversationHistory.latestMessagePreview(from: multiMessages) == "3 images")

    // 3. Image-only first user message followed by assistant text reply -> title "2 images", preview is assistant reply text.
    let withReply = [
        ChatMessage(id: "u3", role: "user", text: "", attachments: [img1, img2]),
        ChatMessage(id: "a3", role: "assistant", text: "That looks like a mountain lake."),
    ]
    #expect(StateStore.derivedTitle(from: withReply) == "2 images")
    #expect(ConversationHistory.latestMessagePreview(from: withReply) == "That looks like a mountain lake.")

    // 4. Text conversation whose latest message is an image-only user message -> preview falls back to "2 images".
    let latestImageOnly = [
        ChatMessage(id: "u4", role: "user", text: "Help debug this layout"),
        ChatMessage(id: "a4", role: "assistant", text: "Sure, share a screenshot."),
        ChatMessage(id: "u5", role: "user", text: "", attachments: [img1, img2]),
    ]
    #expect(StateStore.derivedTitle(from: latestImageOnly) == "Help debug this layout")
    #expect(ConversationHistory.latestMessagePreview(from: latestImageOnly) == "2 images")

    // 5. Image + text user message keeps text-derived title and preview.
    let textAndImage = [
        ChatMessage(id: "u6", role: "user", text: "Compare these mockups", attachments: [img1, img2]),
    ]
    #expect(StateStore.derivedTitle(from: textAndImage) == "Compare these mockups")
    #expect(ConversationHistory.latestMessagePreview(from: textAndImage) == "Compare these mockups")
}

@Test func historySearchMatchesOnlyTitlesAndVisibleMessageTextNotAttachmentMetadataOrBinaries() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-history-search-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")

    let draft1 = DraftImageAttachment(
        id: "secret-attachment-token",
        mediaType: "image/jpeg",
        width: 100,
        height: 80,
        data: Data("EMBEDDED_BINARY_WATERMARK_XYZ".utf8)
    )
    let draft2 = DraftImageAttachment(
        id: "another-hidden-id",
        mediaType: "image/png",
        width: 100,
        height: 80,
        data: Data("SECOND_BINARY_MARKER_999".utf8)
    )
    let savedMeta1 = try StateStore.saveAttachment(draft1, conversationId: "conv-img-only", stateURL: stateURL, env: [:])
    let savedMeta2 = try StateStore.saveAttachment(draft2, conversationId: "conv-img-only", stateURL: stateURL, env: [:])

    let imageOnlyConv = SavedConversation(
        id: "conv-img-only",
        title: StateStore.derivedTitle(from: [ChatMessage(id: "u1", role: "user", text: "", attachments: [savedMeta1, savedMeta2])]),
        createdAt: "2026-05-10T10:00:00.000Z",
        updatedAt: "2026-05-10T10:00:00.000Z",
        model: "openai/gpt-4.1-mini",
        messages: [
            ChatMessage(id: "u1", role: "user", text: "", attachments: [savedMeta1, savedMeta2]),
            ChatMessage(id: "a1", role: "assistant", text: "Two architectural blueprints."),
        ]
    )
    let textWithImageConv = SavedConversation(
        id: "conv-text-img",
        title: "Chart breakdown",
        createdAt: "2026-05-11T10:00:00.000Z",
        updatedAt: "2026-05-11T10:00:00.000Z",
        model: "openai/gpt-4.1-mini",
        messages: [
            ChatMessage(id: "u2", role: "user", text: "Explain the Q3 revenue dip", attachments: [savedMeta1]),
        ]
    )
    try StateStore.saveActiveConversation(imageOnlyConv, to: stateURL)
    try StateStore.saveActiveConversation(textWithImageConv, to: stateURL)

    let loaded = StateStore.loadConversations(stateURL: stateURL, env: [:])
    #expect(loaded.count == 2)

    // Must NOT match attachment ID, mediaType, or bytes inside the attachment file on disk.
    #expect(ConversationHistory.search(loaded, query: "secret-attachment-token").isEmpty)
    #expect(ConversationHistory.search(loaded, query: "jpeg").isEmpty)
    #expect(ConversationHistory.search(loaded, query: "EMBEDDED_BINARY_WATERMARK_XYZ").isEmpty)
    #expect(ConversationHistory.search(loaded, query: "SECOND_BINARY_MARKER_999").isEmpty)

    // Matches visible message text in conversations with attachments.
    let blueprintHits = ConversationHistory.search(loaded, query: "blueprints")
    #expect(blueprintHits.map(\.id) == ["conv-img-only"])
    #expect(blueprintHits.first?.firstMatchingMessageId == "a1")

    let revenueHits = ConversationHistory.search(loaded, query: "revenue")
    #expect(revenueHits.map(\.id) == ["conv-text-img"])
    #expect(revenueHits.first?.firstMatchingMessageId == "u2")

    // Matches fallback title ("2 images") because it is the conversation title.
    let titleHits = ConversationHistory.search(loaded, query: "2 images")
    #expect(titleHits.map(\.id) == ["conv-img-only"])
    #expect(titleHits.first?.title == "2 images")
}

@Test func deletePruneAndClearAllRemoveConversationAndStrayAttachmentDirectories() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-history-cleanup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let stateURL = dir.appendingPathComponent("state.json")
    let now = try #require(StateStore.parseTimestamp("2026-05-15T10:00:00.000Z"))

    func saveConversationWithAttachment(id: String, updatedAt: String) throws -> URL {
        let draft = DraftImageAttachment(
            id: "att-\(id)",
            mediaType: "image/jpeg",
            width: 64,
            height: 64,
            data: Data("jpeg-\(id)".utf8)
        )
        let meta = try StateStore.saveAttachment(draft, conversationId: id, stateURL: stateURL, env: [:])
        let conv = SavedConversation(
            id: id,
            title: "Image",
            createdAt: updatedAt,
            updatedAt: updatedAt,
            model: "openai/gpt-4.1-mini",
            messages: [ChatMessage(id: "u-\(id)", role: "user", text: "", attachments: [meta])]
        )
        try StateStore.saveActiveConversation(conv, to: stateURL)
        return try #require(StateStore.attachmentURL(conversationId: id, attachment: meta, stateURL: stateURL, env: [:]))
            .deletingLastPathComponent()
    }

    let deleteTargetDir = try saveConversationWithAttachment(id: "conv-delete", updatedAt: "2026-05-14T10:00:00.000Z")
    let expiredDir = try saveConversationWithAttachment(id: "conv-expired", updatedAt: "2026-04-01T10:00:00.000Z")
    let freshDir = try saveConversationWithAttachment(id: "conv-fresh", updatedAt: "2026-05-14T12:00:00.000Z")

    // Also create an orphaned attachment directory (no matching conversation JSON) to verify deleteConversation cleans it up too.
    let orphanDraft = DraftImageAttachment(id: "att-orphan", mediaType: "image/png", width: 32, height: 32, data: Data("orphan".utf8))
    let orphanMeta = try StateStore.saveAttachment(orphanDraft, conversationId: "conv-orphan", stateURL: stateURL, env: [:])
    let orphanDir = try #require(StateStore.attachmentURL(conversationId: "conv-orphan", attachment: orphanMeta, stateURL: stateURL, env: [:]))
        .deletingLastPathComponent()

    // 1. Single-conversation delete removes its attachment directory and leaves others intact.
    let deleted = try StateStore.deleteConversation(id: "conv-delete", now: now, stateURL: stateURL, env: [:])
    #expect(deleted.removed)
    #expect(!FileManager.default.fileExists(atPath: deleteTargetDir.path))
    #expect(FileManager.default.fileExists(atPath: expiredDir.path))
    #expect(FileManager.default.fileExists(atPath: freshDir.path))

    // Deleting an id that has only a stray attachment directory still removes that directory.
    let deletedOrphan = try StateStore.deleteConversation(id: "conv-orphan", now: now, stateURL: stateURL, env: [:])
    #expect(!deletedOrphan.removed)
    #expect(!FileManager.default.fileExists(atPath: orphanDir.path))

    // 2. Retention pruning (30d) removes conv-expired's attachment directory and preserves conv-fresh's.
    let pruned = try StateStore.pruneExpiredConversations(retention: .days30, now: now, stateURL: stateURL, env: [:])
    #expect(pruned.removedIds == ["conv-expired"])
    #expect(!FileManager.default.fileExists(atPath: expiredDir.path))
    #expect(FileManager.default.fileExists(atPath: freshDir.path))

    // 3. Clear All removes remaining conversation attachment directories AND stray directories + hidden temp entries.
    let attachmentsRoot = StateStore.attachmentsDirectory(stateURL: stateURL, env: [:])
    let strayDir = attachmentsRoot.appendingPathComponent("stray-leftover-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: strayDir, withIntermediateDirectories: true)
    try Data("stray".utf8).write(to: strayDir.appendingPathComponent("ghost.jpg"))
    let hiddenTemp = attachmentsRoot.appendingPathComponent(".tmp-stray")
    try Data("temp".utf8).write(to: hiddenTemp)

    let cleared = try StateStore.clearAllConversations(now: now, stateURL: stateURL, env: [:])
    #expect(cleared.removedIds == ["conv-fresh"])
    #expect(!FileManager.default.fileExists(atPath: freshDir.path))
    #expect(!FileManager.default.fileExists(atPath: strayDir.path))
    #expect(!FileManager.default.fileExists(atPath: hiddenTemp.path))
    let remaining = try FileManager.default.contentsOfDirectory(at: attachmentsRoot, includingPropertiesForKeys: nil, options: [])
    #expect(remaining.isEmpty)
}
