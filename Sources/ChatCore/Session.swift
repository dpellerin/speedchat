import Foundation

public struct ChatMessage: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var role: String
    public var text: String
    public var reasoning: String?
    public var attachments: [ImageAttachment]

    private enum CodingKeys: String, CodingKey {
        case id, role, text, reasoning, attachments
    }

    public init(
        id: String,
        role: String,
        text: String,
        reasoning: String? = nil,
        attachments: [ImageAttachment] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.reasoning = reasoning
        self.attachments = attachments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        role = try container.decode(String.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
        attachments = try container.decodeIfPresent([ImageAttachment].self, forKey: .attachments) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(reasoning, forKey: .reasoning)
        if !attachments.isEmpty {
            try container.encode(attachments, forKey: .attachments)
        }
    }
}

public struct ChatModel: Codable, Identifiable, Equatable, Sendable {
    public var model: String
    public var displayName: String
    public var id: String { model }

    public init(model: String, displayName: String) {
        self.model = model
        self.displayName = displayName
    }
}

public struct BridgeEvent: Codable, Sendable {
    public var type: String
    public var conversationId: String?
    public var messages: [ChatMessage]?
    public var models: [ChatModel]?
    public var model: String?
    public var itemId: String?
    public var delta: String?
    public var text: String?
    public var message: String?
    public var notice: String?
    public var name: String?
    public var durationMs: Double?
    public var busy: Bool?
    public var retryable: Bool?
    public var stateSaveError: String?
    public var executionID: UUID?
    public var history: [HistoryEntry]?
    public var clearedActiveConversation: Bool?
    public var removedConversationIds: [String]?
    public var query: String?
    public var scrollToMessageId: String?

    public init(
        type: String,
        conversationId: String? = nil,
        messages: [ChatMessage]? = nil,
        models: [ChatModel]? = nil,
        model: String? = nil,
        itemId: String? = nil,
        delta: String? = nil,
        text: String? = nil,
        message: String? = nil,
        notice: String? = nil,
        name: String? = nil,
        durationMs: Double? = nil,
        busy: Bool? = nil,
        retryable: Bool? = nil,
        stateSaveError: String? = nil,
        executionID: UUID? = nil,
        history: [HistoryEntry]? = nil,
        clearedActiveConversation: Bool? = nil,
        removedConversationIds: [String]? = nil,
        query: String? = nil,
        scrollToMessageId: String? = nil
    ) {
        self.type = type
        self.conversationId = conversationId
        self.messages = messages
        self.models = models
        self.model = model
        self.itemId = itemId
        self.delta = delta
        self.text = text
        self.message = message
        self.notice = notice
        self.name = name
        self.durationMs = durationMs
        self.busy = busy
        self.retryable = retryable
        self.stateSaveError = stateSaveError
        self.executionID = executionID
        self.history = history
        self.clearedActiveConversation = clearedActiveConversation
        self.removedConversationIds = removedConversationIds
        self.query = query
        self.scrollToMessageId = scrollToMessageId
    }
}

public struct ChatSession: Sendable {
    public static let unconfiguredNotice = "Add an OpenRouter API key in Settings to start chatting."

    public enum Phase: Sendable {
        case unconfigured, connecting, ready, sending, selecting, resetting
    }

    public private(set) var phase: Phase = .unconfigured
    public private(set) var conversationId: String?
    public private(set) var messages = [ChatMessage]()
    public private(set) var transcriptID = UUID()
    public private(set) var scrollTargetMessageId: String?
    public private(set) var models = [ChatModel]()
    public private(set) var selectedModel = ""
    public private(set) var notice = ChatSession.unconfiguredNotice
    public private(set) var lastRequest = ""
    public private(set) var failedUserMessageId: String?
    private var activeUserMessageId: String?
    public private(set) var executionID: UUID?
    private var failureDetails: String?
    public private(set) var failed = false
    public private(set) var metrics = [String: Double]()

    public var canInteract: Bool { phase == .ready }
    public var canOpenHistory: Bool { phase == .ready || phase == .unconfigured }
    public var canSend: Bool { canInteract }
    public var canRetry: Bool {
        guard canInteract, failed, let failedUserMessageId else { return false }
        return messages.contains(where: { $0.id == failedUserMessageId && $0.role == "user" })
    }
    public var errorDetails: String { failureDetails ?? notice }
    public var busy: Bool { [.sending, .selecting, .resetting].contains(phase) }
    public var streaming: Bool { phase == .sending }

    public init() {}

    public mutating func connecting() {
        phase = .connecting
        notice = "Connecting…"
        failed = false
        failureDetails = nil
        activeUserMessageId = nil
        failedUserMessageId = nil
        executionID = nil
    }

    public mutating func unconfigured(_ reason: String = ChatSession.unconfiguredNotice) {
        phase = .unconfigured
        notice = reason
        failed = false
        failureDetails = nil
        activeUserMessageId = nil
        failedUserMessageId = nil
        executionID = nil
    }

    public mutating func beginSend(_ source: String, attachments: [ImageAttachment] = []) -> String? {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, (!text.isEmpty || !attachments.isEmpty) else { return nil }
        let id = UUID().uuidString.lowercased()
        executionID = UUID()
        activeUserMessageId = id
        failedUserMessageId = nil
        scrollTargetMessageId = nil
        phase = .sending
        notice = "Thinking…"
        lastRequest = text
        failed = false
        failureDetails = nil
        messages.append(ChatMessage(id: id, role: "user", text: text, attachments: attachments))
        return text
    }

    public mutating func beginRetry() -> String? {
        guard canRetry, let messageId = failedUserMessageId,
              let index = messages.lastIndex(where: { $0.id == messageId && $0.role == "user" }) else {
            return nil
        }
        if index + 1 < messages.count {
            messages.removeSubrange((index + 1)...)
        }
        executionID = UUID()
        activeUserMessageId = messageId
        failedUserMessageId = nil
        scrollTargetMessageId = nil
        phase = .sending
        notice = "Thinking…"
        failed = false
        failureDetails = nil
        return messageId
    }

    public mutating func beginNewChat() -> Bool {
        guard canInteract else { return false }
        scrollTargetMessageId = nil
        phase = .resetting
        notice = "Starting a new chat…"
        return true
    }

    public mutating func beginModelChange(_ model: String) -> Bool {
        guard canInteract, models.contains(where: { $0.model == model }) else { return false }
        phase = .selecting
        notice = "Changing model…"
        return true
    }

    public mutating func stopping() {
        if streaming { notice = "Stopping…" }
    }

    public mutating func clearScrollTarget() {
        scrollTargetMessageId = nil
    }

    @discardableResult
    public mutating func consumeScrollTarget() -> String? {
        let target = scrollTargetMessageId
        scrollTargetMessageId = nil
        return target
    }

    public func shouldStopIdle(hidden: Bool, elapsed: TimeInterval) -> Bool {
        hidden && !busy && elapsed >= 300
    }

    public mutating func receive(_ event: BridgeEvent) {
        guard event.executionID == nil || event.executionID == executionID else { return }
        switch event.type {
        case "ready", "unconfigured":
            transcriptID = UUID()
            scrollTargetMessageId = event.scrollToMessageId
            conversationId = event.conversationId
            messages = event.messages ?? []
            models = event.models ?? []
            selectedModel = event.model ?? ""
            let isUnconfigured = event.type == "unconfigured"
            phase = isUnconfigured ? .unconfigured : .ready
            notice = isUnconfigured
                ? (event.stateSaveError ?? event.notice ?? Self.unconfiguredNotice)
                : ((event.stateSaveError ?? event.notice) ?? "Ready")
            failed = event.stateSaveError != nil
            failureDetails = event.stateSaveError
            lastRequest = ""
            activeUserMessageId = nil
            failedUserMessageId = nil
            executionID = nil
        case "modelsUpdated":
            let updatedModels = event.models ?? models
            models = updatedModels
            if let updated = event.model, !updated.isEmpty {
                selectedModel = updated
            }
            if !updatedModels.isEmpty {
                if phase == .unconfigured {
                    phase = .ready
                    notice = "Ready"
                    failed = false
                    failureDetails = nil
                    failedUserMessageId = nil
                }
            } else if !streaming {
                phase = .unconfigured
                notice = event.notice ?? Self.unconfiguredNotice
                failed = false
                failureDetails = nil
                activeUserMessageId = nil
                failedUserMessageId = nil
                executionID = nil
            }
        case "modelSelected":
            guard phase == .selecting else { return }
            selectedModel = event.model ?? selectedModel
            phase = .ready
            notice = "Ready"
            failureDetails = nil
        case "replyPlaceholderRemoved":
            guard streaming, let id = event.itemId else { return }
            messages.removeAll { $0.id == id && $0.role == "assistant" }
        case "delta", "message":
            guard streaming else { return }
            let id = event.itemId ?? "assistant"
            if let i = messages.firstIndex(where: { $0.id == id }) {
                if event.type == "delta" {
                    messages[i].text += event.delta ?? ""
                } else {
                    messages[i].text = event.text ?? ""
                }
            } else {
                let text = event.type == "delta" ? (event.delta ?? "") : (event.text ?? "")
                messages.append(ChatMessage(id: id, role: "assistant", text: text))
            }
        case "searching":
            if streaming { notice = "Searching the web…" }
        case "done":
            guard streaming else { return }
            if let id = event.conversationId { conversationId = id }
            phase = .ready
            activeUserMessageId = nil
            failedUserMessageId = nil
            executionID = nil
            if !failed { notice = event.stateSaveError ?? "Ready" }
        case "error":
            guard phase != .unconfigured else { return }
            if let id = event.conversationId { conversationId = id }
            if phase == .sending {
                if event.retryable == false {
                    if let activeId = activeUserMessageId {
                        messages.removeAll { $0.id == activeId && $0.role == "user" }
                    }
                    failedUserMessageId = nil
                } else {
                    failedUserMessageId = activeUserMessageId
                }
            }
            failed = true
            notice = event.message ?? "Something went wrong."
            failureDetails = notice
            phase = phase == .connecting ? .unconfigured : (event.busy == true ? .sending : .ready)
            if !streaming {
                activeUserMessageId = nil
                executionID = nil
            }
        case "metric":
            if let name = event.name, let ms = event.durationMs {
                metrics[name] = ms
            }
        default:
            break
        }
    }
}
