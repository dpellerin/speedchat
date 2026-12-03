import Foundation

// ChatClient owns this value under its conversation lock.
struct ConversationContinuity {
    var conversationId: String?
    var createdAt: String?
    var updatedAt: String?
    var messages: [ChatMessage] = []

    init() {}

    init(restoring saved: PersistedState) {
        self.conversationId = saved.conversationId
        self.createdAt = saved.createdAt
        self.updatedAt = saved.updatedAt
        self.messages = saved.messages ?? []
    }

    init(restoring saved: SavedConversation) {
        self.conversationId = saved.id
        self.createdAt = saved.createdAt
        self.updatedAt = saved.updatedAt
        self.messages = saved.messages
    }

    mutating func save(
        model: String,
        to url: URL?,
        env: [String: String],
        now: Date = Date(),
        touchActivity: Bool = true
    ) throws {
        let target = url ?? StateStore.stateURL(env: env)
        let timestamp = StateStore.formatTimestamp(now)
        if !messages.isEmpty {
            let id = conversationId ?? UUID().uuidString.lowercased()
            let created = createdAt ?? timestamp
            let updated = (touchActivity || updatedAt == nil) ? timestamp : (updatedAt ?? timestamp)
            let record = SavedConversation(
                id: id,
                title: StateStore.derivedTitle(from: messages),
                createdAt: created,
                updatedAt: updated,
                model: model,
                messages: messages
            )
            try StateStore.saveActiveConversation(record, to: target)
            conversationId = id
            createdAt = created
            updatedAt = updated
        } else {
            try StateStore.saveBlankActiveState(
                model: model,
                updatedAt: timestamp,
                to: target
            )
        }
    }
}
