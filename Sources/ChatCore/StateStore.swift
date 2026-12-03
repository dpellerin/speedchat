import Foundation

public struct SavedConversation: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var createdAt: String
    public var updatedAt: String
    public var model: String
    public var messages: [ChatMessage]

    public init(
        id: String,
        title: String,
        createdAt: String,
        updatedAt: String,
        model: String,
        messages: [ChatMessage]
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.model = model
        self.messages = messages
    }
}

public struct PersistedState: Codable, Equatable, Sendable {
    public static let currentVersion = 4
    static let legacyVersion = 3

    public var version: Int
    public var conversationId: String?
    public var title: String?
    public var createdAt: String?
    public var model: String
    public var updatedAt: String
    public var messages: [ChatMessage]?

    public init(
        version: Int = Self.currentVersion,
        conversationId: String? = nil,
        title: String? = nil,
        createdAt: String? = nil,
        model: String,
        updatedAt: String,
        messages: [ChatMessage]? = nil
    ) {
        self.version = version
        self.conversationId = conversationId
        self.title = title
        self.createdAt = createdAt
        self.model = model
        self.updatedAt = updatedAt
        self.messages = messages
    }
}

private struct ActiveStateRecord: Codable {
    var version: Int
    var activeConversationId: String?
    var model: String
    var updatedAt: String
}

public enum StateStore {
    public static func stateDirectory(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = env["SPEEDCHAT_STATE_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SpeedChat")
    }

    public static func stateURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        stateDirectory(env: env).appendingPathComponent("state.json")
    }

    public static func conversationsDirectory(
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        StateLocation(stateURL: url, env: env).conversationsDirectory
    }

    public static func attachmentsDirectory(
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        StateLocation(stateURL: url, env: env).attachmentsDirectory
    }

    static func formatTimestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func parseTimestamp(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }

    static func derivedTitle(from messages: [ChatMessage]) -> String {
        if let firstUser = messages.first(where: { $0.role == "user" }) {
            return ChatClient.conversationTitle(firstUser.text, attachmentCount: firstUser.attachments.count)
        }
        return "New chat"
    }

    private static func isValidConversationId(_ id: String) -> Bool {
        !id.isEmpty && !id.contains("/") && !id.contains("\\") && !id.hasPrefix(".") && id != ".."
    }

    private static func isValidAttachmentId(_ id: String) -> Bool {
        isValidConversationId(id)
    }

    public static func attachmentURL(
        conversationId: String,
        attachment: ImageAttachment,
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL? {
        guard isValidConversationId(conversationId),
              isValidAttachmentId(attachment.id),
              let dir = StateLocation(stateURL: url, env: env).attachmentDirectory(id: conversationId) else {
            return nil
        }
        return dir.appendingPathComponent(attachment.fileName)
    }

    @discardableResult
    public static func saveAttachment(
        _ attachment: DraftImageAttachment,
        conversationId: String,
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> ImageAttachment {
        let location = StateLocation(stateURL: url, env: env)
        guard isValidConversationId(conversationId),
              isValidAttachmentId(attachment.id),
              let convDir = location.attachmentDirectory(id: conversationId) else {
            throw NSError(domain: "SpeedChat.Persistence", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Invalid attachment identifier.",
            ])
        }
        try ensurePrivateDirectory(location.stateDirectory)
        try ensurePrivateDirectory(location.attachmentsDirectory)
        try ensurePrivateDirectory(convDir)
        let metadata = attachment.metadata
        let destURL = convDir.appendingPathComponent(metadata.fileName)
        try writePrivateFile(attachment.data, to: destURL)
        return metadata
    }

    public static func loadAttachmentData(
        conversationId: String,
        attachment: ImageAttachment,
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> Data? {
        guard let fileURL = attachmentURL(
            conversationId: conversationId,
            attachment: attachment,
            stateURL: url,
            env: env
        ) else {
            return nil
        }
        return try? Data(contentsOf: fileURL)
    }

    private static func isOpenRouterModel(_ model: String) -> Bool {
        model.contains("/")
    }

    private static func parseAttachments(_ raw: Any?) -> [ImageAttachment] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let id = item["id"] as? String, isValidAttachmentId(id),
                  let mediaType = item["mediaType"] as? String, !mediaType.isEmpty,
                  let width = item["width"] as? Int, width > 0,
                  let height = item["height"] as? Int, height > 0,
                  let byteSize = item["byteSize"] as? Int, byteSize >= 0 else {
                return nil
            }
            return ImageAttachment(id: id, mediaType: mediaType, width: width, height: height, byteSize: byteSize)
        }
    }

    private static func parseMessages(_ rawMessages: [[String: Any]]) -> [ChatMessage] {
        rawMessages.compactMap { item in
            guard let id = item["id"] as? String,
                  let role = item["role"] as? String, (role == "user" || role == "assistant"),
                  let text = item["text"] as? String else {
                return nil
            }
            let attachments = role == "user" ? parseAttachments(item["attachments"]) : []
            return ChatMessage(
                id: id,
                role: role,
                text: text,
                reasoning: role == "assistant" ? item["reasoning"] as? String : nil,
                attachments: attachments
            )
        }
    }

    private static func decodeConversation(from url: URL) -> SavedConversation? {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = raw["id"] as? String, isValidConversationId(id),
              let model = raw["model"] as? String, isOpenRouterModel(model),
              let updatedAt = raw["updatedAt"] as? String, !updatedAt.isEmpty,
              let rawMessages = raw["messages"] as? [[String: Any]] else {
            return nil
        }
        let messages = parseMessages(rawMessages)
        guard !messages.isEmpty else { return nil }
        let rawTitle = (raw["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = rawTitle.isEmpty ? derivedTitle(from: messages) : rawTitle
        let createdAt = (raw["createdAt"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? updatedAt
        return SavedConversation(
            id: id,
            title: title,
            createdAt: createdAt,
            updatedAt: updatedAt,
            model: model,
            messages: messages
        )
    }

    private static func persistedState(from saved: SavedConversation) -> PersistedState {
        PersistedState(
            version: PersistedState.currentVersion,
            conversationId: saved.id,
            title: saved.title,
            createdAt: saved.createdAt,
            model: saved.model,
            updatedAt: saved.updatedAt,
            messages: saved.messages
        )
    }

    private struct StateLocation {
        let stateURL: URL

        init(stateURL url: URL? = nil, env: [String: String] = ProcessInfo.processInfo.environment) {
            self.stateURL = url ?? StateStore.stateURL(env: env)
        }

        init(resolved stateURL: URL) {
            self.stateURL = stateURL
        }

        var stateDirectory: URL {
            stateURL.deletingLastPathComponent()
        }

        var conversationsDirectory: URL {
            stateDirectory.appendingPathComponent("conversations", isDirectory: true)
        }

        var attachmentsDirectory: URL {
            stateDirectory.appendingPathComponent("attachments", isDirectory: true)
        }

        func conversationURL(id: String) -> URL? {
            guard StateStore.isValidConversationId(id) else { return nil }
            return conversationsDirectory.appendingPathComponent("\(id).json")
        }

        func attachmentDirectory(id: String) -> URL? {
            guard StateStore.isValidConversationId(id) else { return nil }
            return attachmentsDirectory.appendingPathComponent(id, isDirectory: true)
        }

        func removeAttachmentsIfExists(for id: String) throws {
            if let dir = attachmentDirectory(id: id) {
                try StateStore.removeFileIfExists(at: dir)
            }
        }

        func readActiveStateRecord() -> ActiveStateRecord? {
            guard let data = try? Data(contentsOf: stateURL),
                  let record = try? JSONDecoder().decode(ActiveStateRecord.self, from: data),
                  record.version == PersistedState.currentVersion else {
                return nil
            }
            return record
        }

        @discardableResult
        func migrateLegacyIfNeeded() -> PersistedState? {
            guard let data = try? Data(contentsOf: stateURL),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let version = raw["version"] as? Int, version == PersistedState.legacyVersion else {
                return nil
            }
            return migrateLegacyV3(raw: raw)
        }

        func migrateLegacyV3(raw: [String: Any]) -> PersistedState? {
            guard let model = raw["model"] as? String, !model.isEmpty,
                  let updatedAt = raw["updatedAt"] as? String, !updatedAt.isEmpty else {
                try? StateStore.removeFileIfExists(at: stateURL)
                return nil
            }
            guard StateStore.isOpenRouterModel(model) else {
                try? StateStore.removeFileIfExists(at: stateURL)
                return nil
            }
            guard let rawMessages = raw["messages"] as? [[String: Any]] else {
                // Legacy pre-ADR-0001 v3 Codex-only record without saved messages: delete.
                try? StateStore.removeFileIfExists(at: stateURL)
                return nil
            }
            let validMessages = StateStore.parseMessages(rawMessages)
            if validMessages.isEmpty {
                try? saveBlankActiveState(model: model, updatedAt: updatedAt)
                return PersistedState(
                    version: PersistedState.currentVersion,
                    conversationId: nil,
                    model: model,
                    updatedAt: updatedAt,
                    messages: []
                )
            }
            let id = UUID().uuidString.lowercased()
            let record = SavedConversation(
                id: id,
                title: StateStore.derivedTitle(from: validMessages),
                createdAt: updatedAt,
                updatedAt: updatedAt,
                model: model,
                messages: validMessages
            )
            try? saveActiveConversation(record)
            return StateStore.persistedState(from: record)
        }

        func cleanupLegacyConversations() {
            var removedIds = Set<String>()
            if let entries = try? FileManager.default.contentsOfDirectory(
                at: conversationsDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for entry in entries where entry.pathExtension == "json" {
                    guard let data = try? Data(contentsOf: entry),
                          let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        continue
                    }
                    let model = raw["model"] as? String
                    let validMessages = (raw["messages"] as? [[String: Any]]).map(StateStore.parseMessages) ?? []
                    let isLegacyModel = model.map { !StateStore.isOpenRouterModel($0) } ?? true
                    if isLegacyModel || validMessages.isEmpty {
                        try? StateStore.removeFileIfExists(at: entry)
                        if let rawId = raw["id"] as? String, StateStore.isValidConversationId(rawId) {
                            try? removeAttachmentsIfExists(for: rawId)
                            removedIds.insert(rawId)
                        }
                        let stem = entry.deletingPathExtension().lastPathComponent
                        if StateStore.isValidConversationId(stem) {
                            try? removeAttachmentsIfExists(for: stem)
                            removedIds.insert(stem)
                        }
                    }
                }
            }

            guard let data = try? Data(contentsOf: stateURL),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let version = raw["version"] as? Int, version == PersistedState.currentVersion else {
                return
            }
            let model = raw["model"] as? String ?? ""
            let updatedAt = raw["updatedAt"] as? String ?? StateStore.formatTimestamp(Date())
            if let activeId = raw["activeConversationId"] as? String {
                let activeMissing = removedIds.contains(activeId)
                    || conversationURL(id: activeId).map { !FileManager.default.fileExists(atPath: $0.path) } ?? true
                if activeMissing {
                    if StateStore.isOpenRouterModel(model) {
                        try? saveBlankActiveState(model: model, updatedAt: updatedAt)
                    } else {
                        try? StateStore.removeFileIfExists(at: stateURL)
                    }
                }
            } else if !StateStore.isOpenRouterModel(model) || (raw["needsLegacyHistory"] as? Bool) == true {
                try? StateStore.removeFileIfExists(at: stateURL)
            }
        }

        func loadConversation(id: String) -> SavedConversation? {
            _ = migrateLegacyIfNeeded()
            cleanupLegacyConversations()
            guard let fileURL = conversationURL(id: id) else { return nil }
            return StateStore.decodeConversation(from: fileURL)
        }

        func readConversations() -> [SavedConversation] {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: conversationsDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            let records = entries
                .filter { $0.pathExtension == "json" }
                .compactMap { StateStore.decodeConversation(from: $0) }
            return records.sorted { lhs, rhs in
                let lDate = StateStore.parseTimestamp(lhs.updatedAt) ?? .distantPast
                let rDate = StateStore.parseTimestamp(rhs.updatedAt) ?? .distantPast
                if lDate != rDate { return lDate > rDate }
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.id < rhs.id
            }
        }

        func loadConversations() -> [SavedConversation] {
            _ = migrateLegacyIfNeeded()
            cleanupLegacyConversations()
            return readConversations()
        }

        func clearActiveStateIfNeeded(_ activeRecord: ActiveStateRecord?, removedActive: Bool, now: Date) throws {
            guard removedActive, let activeRecord else { return }
            try saveBlankActiveState(
                model: activeRecord.model,
                updatedAt: StateStore.formatTimestamp(now)
            )
        }

        func pruneExpiredConversations(retention: HistoryRetention, now: Date) throws -> (removedIds: Set<String>, removedActive: Bool) {
            _ = migrateLegacyIfNeeded()
            cleanupLegacyConversations()
            guard retention.days != nil else { return ([], false) }
            let activeRecord = readActiveStateRecord()
            let conversations = readConversations()
            var removedIds = Set<String>()
            for conversation in conversations where retention.isExpired(updatedAt: conversation.updatedAt, relativeTo: now) {
                if let fileURL = conversationURL(id: conversation.id) {
                    try StateStore.removeFileIfExists(at: fileURL)
                    try removeAttachmentsIfExists(for: conversation.id)
                    removedIds.insert(conversation.id)
                }
            }
            let removedActive = activeRecord?.activeConversationId.map { removedIds.contains($0) } ?? false
            try clearActiveStateIfNeeded(activeRecord, removedActive: removedActive, now: now)
            return (removedIds, removedActive)
        }

        func clearAllConversations(now: Date) throws -> (removedIds: Set<String>, removedActive: Bool) {
            _ = migrateLegacyIfNeeded()
            cleanupLegacyConversations()
            let activeRecord = readActiveStateRecord()
            let conversations = readConversations()
            var removedIds = Set<String>()
            for conversation in conversations {
                if let fileURL = conversationURL(id: conversation.id) {
                    try StateStore.removeFileIfExists(at: fileURL)
                    try removeAttachmentsIfExists(for: conversation.id)
                    removedIds.insert(conversation.id)
                }
            }
            // Also remove any stray/corrupt .json files in conversations/ and attachment folders so Clear All leaves directories clean.
            if let entries = try? FileManager.default.contentsOfDirectory(
                at: conversationsDirectory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for entry in entries where entry.pathExtension == "json" {
                    try StateStore.removeFileIfExists(at: entry)
                }
            }
            if let attachmentEntries = try? FileManager.default.contentsOfDirectory(
                at: attachmentsDirectory,
                includingPropertiesForKeys: nil,
                options: []
            ) {
                for entry in attachmentEntries {
                    try StateStore.removeFileIfExists(at: entry)
                }
            }
            let removedActive = activeRecord?.activeConversationId != nil
            try clearActiveStateIfNeeded(activeRecord, removedActive: removedActive, now: now)
            return (removedIds, removedActive)
        }

        func deleteConversation(id: String, now: Date) throws -> (removed: Bool, removedActive: Bool) {
            _ = migrateLegacyIfNeeded()
            cleanupLegacyConversations()
            guard let fileURL = conversationURL(id: id) else {
                return (false, false)
            }
            let activeRecord = readActiveStateRecord()
            let existed = FileManager.default.fileExists(atPath: fileURL.path)
            if existed {
                try StateStore.removeFileIfExists(at: fileURL)
            }
            try removeAttachmentsIfExists(for: id)
            let removedActive = activeRecord?.activeConversationId == id
            try clearActiveStateIfNeeded(activeRecord, removedActive: removedActive, now: now)
            return (existed, removedActive)
        }

        func load() -> PersistedState? {
            if let migrated = migrateLegacyIfNeeded() {
                cleanupLegacyConversations()
                return migrated
            }
            cleanupLegacyConversations()

            guard let data = try? Data(contentsOf: stateURL),
                  let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let version = raw["version"] as? Int else {
                return nil
            }

            guard version == PersistedState.currentVersion,
                  let model = raw["model"] as? String, !model.isEmpty,
                  let updatedAt = raw["updatedAt"] as? String, !updatedAt.isEmpty else {
                return nil
            }

            if let activeId = raw["activeConversationId"] as? String,
               StateStore.isValidConversationId(activeId),
               let fileURL = conversationURL(id: activeId),
               let saved = StateStore.decodeConversation(from: fileURL) {
                return StateStore.persistedState(from: saved)
            }

            guard StateStore.isOpenRouterModel(model) else { return nil }
            return PersistedState(
                version: PersistedState.currentVersion,
                conversationId: nil,
                model: model,
                updatedAt: updatedAt,
                messages: []
            )
        }

        func saveActiveConversation(_ record: SavedConversation) throws {
            guard let destURL = conversationURL(id: record.id) else {
                throw NSError(domain: "SpeedChat.Persistence", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid conversation identifier.",
                ])
            }
            try StateStore.ensurePrivateDirectory(stateDirectory)
            try StateStore.ensurePrivateDirectory(conversationsDirectory)

            let conversationData = try StateStore.encodeJSON(record)
            let activeState = ActiveStateRecord(
                version: PersistedState.currentVersion,
                activeConversationId: record.id,
                model: record.model,
                updatedAt: record.updatedAt
            )
            let activeData = try StateStore.encodeJSON(activeState)

            // Stage conversation file first, then commit state.json before replacing the
            // saved conversation so a failed state.json write never mutates the last
            // readable conversation journal on disk.
            let convTempURL = try StateStore.writeStagedTempFile(conversationData, in: conversationsDirectory)
            var convCommitted = false
            defer {
                if !convCommitted { try? FileManager.default.removeItem(at: convTempURL) }
            }
            try StateStore.writePrivateFile(activeData, to: stateURL)
            try StateStore.replaceFile(at: destURL, withTemp: convTempURL)
            convCommitted = true
        }

        func setActiveConversation(_ record: SavedConversation, model: String) throws {
            guard StateStore.isValidConversationId(record.id) else {
                throw NSError(domain: "SpeedChat.Persistence", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid conversation identifier.",
                ])
            }
            let activeState = ActiveStateRecord(
                version: PersistedState.currentVersion,
                activeConversationId: record.id,
                model: model,
                updatedAt: record.updatedAt
            )
            let activeData = try StateStore.encodeJSON(activeState)
            try StateStore.writePrivateFile(activeData, to: stateURL)
        }

        func saveBlankActiveState(
            model: String,
            updatedAt: String
        ) throws {
            let activeState = ActiveStateRecord(
                version: PersistedState.currentVersion,
                activeConversationId: nil,
                model: model,
                updatedAt: updatedAt
            )
            let activeData = try StateStore.encodeJSON(activeState)
            try StateStore.writePrivateFile(activeData, to: stateURL)
        }
    }

    public static func loadConversation(
        id: String,
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> SavedConversation? {
        StateLocation(stateURL: url, env: env).loadConversation(id: id)
    }

    public static func loadConversations(
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> [SavedConversation] {
        StateLocation(stateURL: url, env: env).loadConversations()
    }

    public static func countSavedConversations(
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int {
        StateLocation(stateURL: url, env: env).loadConversations().count
    }

    public static func countExpiredConversations(
        retention: HistoryRetention,
        now: Date = Date(),
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> Int {
        guard retention.days != nil else { return 0 }
        return StateLocation(stateURL: url, env: env).loadConversations().filter {
            retention.isExpired(updatedAt: $0.updatedAt, relativeTo: now)
        }.count
    }

    private static func removeFileIfExists(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            return
        }
    }

    @discardableResult
    public static func pruneExpiredConversations(
        retention: HistoryRetention,
        now: Date = Date(),
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> (removedIds: Set<String>, removedActive: Bool) {
        try StateLocation(stateURL: url, env: env).pruneExpiredConversations(retention: retention, now: now)
    }

    @discardableResult
    public static func clearAllConversations(
        now: Date = Date(),
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> (removedIds: Set<String>, removedActive: Bool) {
        try StateLocation(stateURL: url, env: env).clearAllConversations(now: now)
    }

    @discardableResult
    public static func deleteConversation(
        id: String,
        now: Date = Date(),
        stateURL url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> (removed: Bool, removedActive: Bool) {
        try StateLocation(stateURL: url, env: env).deleteConversation(id: id, now: now)
    }

    public static func load(from url: URL? = nil, env: [String: String] = ProcessInfo.processInfo.environment) -> PersistedState? {
        StateLocation(stateURL: url, env: env).load()
    }

    private static func ensurePrivateDirectory(_ dir: URL) throws {
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }

    private static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(value)
        data.append(10)
        return data
    }

    private static func writeStagedTempFile(_ data: Data, in directory: URL) throws -> URL {
        let tempURL = directory.appendingPathComponent(".tmp-\(UUID().uuidString.lowercased())")
        guard FileManager.default.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: 0o600]
        ) else {
            let code = errno != 0 ? errno : EIO
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
        return tempURL
    }

    private static func replaceFile(at destination: URL, withTemp tempURL: URL) throws {
        if Darwin.rename(tempURL.path, destination.path) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func writePrivateFile(_ data: Data, to target: URL) throws {
        let dir = target.deletingLastPathComponent()
        try ensurePrivateDirectory(dir)
        let tempURL = try writeStagedTempFile(data, in: dir)
        var committed = false
        defer {
            if !committed { try? FileManager.default.removeItem(at: tempURL) }
        }
        try replaceFile(at: target, withTemp: tempURL)
        committed = true
    }

    static func saveActiveConversation(_ record: SavedConversation, to target: URL) throws {
        try StateLocation(resolved: target).saveActiveConversation(record)
    }

    static func setActiveConversation(_ record: SavedConversation, model: String, to target: URL) throws {
        try StateLocation(resolved: target).setActiveConversation(record, model: model)
    }

    static func saveBlankActiveState(
        model: String,
        updatedAt: String,
        to target: URL
    ) throws {
        try StateLocation(resolved: target).saveBlankActiveState(
            model: model,
            updatedAt: updatedAt
        )
    }

    public static func save(
        model: String,
        to url: URL? = nil,
        messages: [ChatMessage]? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        let location = StateLocation(stateURL: url, env: env)
        let now = formatTimestamp(Date())
        if let messages, !messages.isEmpty {
            let id = UUID().uuidString.lowercased()
            let record = SavedConversation(
                id: id,
                title: derivedTitle(from: messages),
                createdAt: now,
                updatedAt: now,
                model: model,
                messages: messages
            )
            try location.saveActiveConversation(record)
        } else {
            try location.saveBlankActiveState(
                model: model,
                updatedAt: now
            )
        }
    }

    public static func friendlyError(_ error: Error) -> String {
        if let providerError = error as? OpenRouterHTTPError { return providerError.message }
        return friendlyErrorMessage(error.localizedDescription)
    }

    public static func friendlyErrorMessage(_ raw: String) -> String {
        let cleaned = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Something went wrong." : cleaned
    }
}
