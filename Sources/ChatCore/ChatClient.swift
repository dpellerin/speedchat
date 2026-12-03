import Foundation

public struct ReadyState: Equatable, Sendable {
    public var conversationId: String?
    public var messages: [ChatMessage]
    public var resumed: Bool
    public var model: String
    public var models: [ChatModel]
    public var openRouterConfigured: Bool
    public var stateSaveError: String?

    public init(
        conversationId: String? = nil,
        messages: [ChatMessage],
        resumed: Bool,
        model: String,
        models: [ChatModel],
        openRouterConfigured: Bool = false,
        stateSaveError: String? = nil
    ) {
        self.conversationId = conversationId
        self.messages = messages
        self.resumed = resumed
        self.model = model
        self.models = models
        self.openRouterConfigured = openRouterConfigured
        self.stateSaveError = stateSaveError
    }
}

public struct ChatClientOptions: Sendable {
    public var openRouterFetch: OpenRouterFetch?
    public var openRouterConfigURL: URL?
    public var stateURL: URL?
    public var env: [String: String]
    public var now: @Sendable () -> Date
    public var historyRetention: HistoryRetention

    public init(
        openRouterFetch: OpenRouterFetch? = nil,
        openRouterConfigURL: URL? = nil,
        stateURL: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment,
        now: @escaping @Sendable () -> Date = Date.init,
        historyRetention: HistoryRetention = .defaultPolicy
    ) {
        self.openRouterFetch = openRouterFetch
        self.openRouterConfigURL = openRouterConfigURL
        self.stateURL = stateURL
        self.env = env
        self.now = now
        self.historyRetention = historyRetention
    }
}

public final class ChatClient: @unchecked Sendable {
    public static func defaultModel(from models: [ChatModel]) -> String {
        models.first?.model ?? ""
    }

    public static func conversationTitle(_ text: String, attachmentCount: Int = 0) -> String {
        var title = text
            .replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[`#*_]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[\u0000-\u001f\u007f]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"^(?:hey[,!]?\s+|please\s+)?(?:can|could|would) you (?:please )?(?:help me |tell me |explain to me )?"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"^(?:please |help me )"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"[.!?]+$"#, with: "", options: .regularExpression)
        if title.isEmpty {
            return attachmentCount > 0 ? ConversationHistory.imageFallbackLabel(count: attachmentCount) : "New chat"
        }
        let words = title.split(separator: " ").map(String.init)
        title = words.prefix(10).joined(separator: " ")
        if title.count > 72 {
            let sliced = String(title.prefix(69)).replacingOccurrences(of: #"\s+\S*$"#, with: "", options: .regularExpression)
            title = sliced + "…"
        } else if words.count > 10 {
            title += "…"
        }
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    private let options: ChatClientOptions
    private let lock = NSRecursiveLock()
    private var retention: HistoryRetention

    private func sync<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private var closeTask: Task<Void, Never>?
    private var conversation = ConversationContinuity()

    private struct PendingSend {
        let model: String
        let openRouterKey: String
    }

    private struct OpenRouterReply {
        let itemId = "or-msg-\(UUID().uuidString.lowercased())"
        var task: Task<Void, Never>?
        var request: Task<OpenRouterHTTPResponse, Error>?
        var streamedText = ""
        var reasoning: String?
    }

    private struct ActiveExecution {
        let id: UUID
        var pendingSend: PendingSend?
        var openRouter: OpenRouterReply
    }

    private var activeExecution: ActiveExecution?

    private var citationSources = [String: CitationSource]()
    private var citationOrder = [String]()
    private var citationStream = StreamingCitationResolver()
    private var linkStream = StreamingLinkResolver()
    private var openRouterConfig = OpenRouterConfig()
    private var models = [ChatModel]()
    private var model = ""

    public var onTurnEvent: (@Sendable (BridgeEvent) -> Void)?
    public var onDelta: (@Sendable (String, String) -> Void)?
    public var onMessage: (@Sendable (String, String) -> Void)?
    public var onDone: (@Sendable () -> Void)?
    public var onSearching: (@Sendable () -> Void)?
    public var onError: (@Sendable (Error) -> Void)?

    public init(options: ChatClientOptions = ChatClientOptions()) {
        self.options = options
        self.retention = options.historyRetention
    }

    public var busy: Bool {
        sync { activeExecution != nil }
    }

    public var conversationId: String? {
        sync { conversation.conversationId }
    }

    public func savedConversations() -> [SavedConversation] {
        sync { StateStore.loadConversations(stateURL: options.stateURL, env: options.env) }
    }

    public func listHistory(query: String = "") -> [HistoryEntry] {
        ConversationHistory.search(savedConversations(), query: query)
    }

    public func countSavedConversations() -> Int {
        sync { StateStore.countSavedConversations(stateURL: options.stateURL, env: options.env) }
    }

    public func countExpiredConversations(for policy: HistoryRetention) -> Int {
        sync {
            StateStore.countExpiredConversations(
                retention: policy,
                now: options.now(),
                stateURL: options.stateURL,
                env: options.env
            )
        }
    }

    private static func busyError() -> NSError {
        NSError(domain: "SpeedChat.Client", code: 4, userInfo: [
            NSLocalizedDescriptionKey: "Wait for the current response or change to finish.",
        ])
    }

    private func requireOpen() throws {
        if closeTask != nil { throw CancellationError() }
    }

    private func ensureIdleLocked() throws {
        if activeExecution != nil {
            throw Self.busyError()
        }
    }

    private func resetCitationStateLocked() {
        citationSources.removeAll()
        citationOrder.removeAll()
        citationStream.reset()
        linkStream.reset()
    }

    private func orderedCitations() -> [CitationSource] {
        citationOrder.compactMap { citationSources[$0] }
    }

    private func recordCitation(_ source: CitationSource) {
        if citationSources[source.refId] == nil {
            citationOrder.append(source.refId)
        }
        citationSources[source.refId] = source
    }

    private func rebuildModelCatalogLocked() {
        models = !openRouterConfig.key.isEmpty ? openRouterConfig.models : []
    }

    private func saveCurrentStateLocked(touchActivity: Bool = true) {
        guard closeTask == nil else { return }
        try? conversation.save(
            model: model,
            to: options.stateURL,
            env: options.env,
            now: options.now(),
            touchActivity: touchActivity
        )
    }

    private func readyStateLocked(resumed: Bool = true, stateSaveError: String? = nil) -> ReadyState {
        ReadyState(
            conversationId: conversation.conversationId,
            messages: conversation.messages,
            resumed: resumed,
            model: model,
            models: models,
            openRouterConfigured: !openRouterConfig.key.isEmpty,
            stateSaveError: stateSaveError
        )
    }

    private func resetToBlankConversationLocked(now: Date) -> ReadyState {
        resetCitationStateLocked()
        conversation = ConversationContinuity()
        let target = options.stateURL ?? StateStore.stateURL(env: options.env)
        var saveError: String?
        do {
            try conversation.save(model: model, to: target, env: options.env, now: now, touchActivity: false)
        } catch {
            saveError = "SpeedChat couldn’t update the active conversation on disk."
        }
        return readyStateLocked(resumed: false, stateSaveError: saveError)
    }

    private func finishHistoryMutationLocked(
        removedCount: Int,
        removedConversationIds: [String] = [],
        activeRemoved: Bool,
        now: Date
    ) -> HistoryMutationResult {
        guard activeRemoved else {
            return HistoryMutationResult(
                removedCount: removedCount,
                clearedActiveConversation: false,
                readyState: nil,
                removedConversationIds: removedConversationIds
            )
        }
        let ready = resetToBlankConversationLocked(now: now)
        return HistoryMutationResult(
            removedCount: removedCount,
            clearedActiveConversation: true,
            readyState: ready,
            removedConversationIds: removedConversationIds
        )
    }

    public func applyHistoryRetention(_ policy: HistoryRetention) throws -> HistoryMutationResult {
        try sync {
            try requireOpen()
            let now = options.now()
            let target = options.stateURL ?? StateStore.stateURL(env: options.env)
            if activeExecution != nil {
                let expired = StateStore.countExpiredConversations(retention: policy, now: now, stateURL: target, env: options.env)
                if expired > 0 {
                    throw Self.busyError()
                }
                retention = policy
                return HistoryMutationResult(removedCount: 0, clearedActiveConversation: false, readyState: nil)
            }
            retention = policy
            let pruned = try StateStore.pruneExpiredConversations(retention: policy, now: now, stateURL: target, env: options.env)
            let activeRemoved = conversation.conversationId.map { pruned.removedIds.contains($0) } ?? false
            return finishHistoryMutationLocked(
                removedCount: pruned.removedIds.count,
                removedConversationIds: pruned.removedIds.sorted(),
                activeRemoved: activeRemoved,
                now: now
            )
        }
    }

    public func clearHistory() throws -> HistoryMutationResult {
        try sync {
            try requireOpen()
            try ensureIdleLocked()
            let now = options.now()
            let target = options.stateURL ?? StateStore.stateURL(env: options.env)
            let cleared = try StateStore.clearAllConversations(now: now, stateURL: target, env: options.env)
            let activeRemoved = conversation.conversationId != nil || !conversation.messages.isEmpty
            return finishHistoryMutationLocked(
                removedCount: cleared.removedIds.count,
                removedConversationIds: cleared.removedIds.sorted(),
                activeRemoved: activeRemoved,
                now: now
            )
        }
    }

    public func deleteConversation(id: String) throws -> HistoryMutationResult {
        try sync {
            try requireOpen()
            try ensureIdleLocked()
            let now = options.now()
            let target = options.stateURL ?? StateStore.stateURL(env: options.env)
            let deleted = try StateStore.deleteConversation(id: id, now: now, stateURL: target, env: options.env)
            let activeRemoved = conversation.conversationId == id
            return finishHistoryMutationLocked(
                removedCount: deleted.removed ? 1 : 0,
                removedConversationIds: deleted.removed ? [id] : [],
                activeRemoved: activeRemoved,
                now: now
            )
        }
    }

    public func openConversation(id: String) throws -> ReadyState {
        try sync {
            try requireOpen()
            try ensureIdleLocked()
            guard let saved = StateStore.loadConversation(id: id, stateURL: options.stateURL, env: options.env) else {
                throw NSError(domain: "SpeedChat.Client", code: 13, userInfo: [
                    NSLocalizedDescriptionKey: "That saved conversation is no longer available.",
                ])
            }
            resetCitationStateLocked()
            conversation = ConversationContinuity(restoring: saved)
            if models.isEmpty {
                model = saved.model
            } else if models.contains(where: { $0.model == saved.model }) {
                model = saved.model
            } else if !models.contains(where: { $0.model == model }) {
                model = Self.defaultModel(from: models)
            }

            let target = options.stateURL ?? StateStore.stateURL(env: options.env)
            var saveError: String?
            do {
                try StateStore.setActiveConversation(saved, model: model, to: target)
            } catch {
                saveError = "SpeedChat couldn’t update the active conversation on disk."
            }
            return readyStateLocked(resumed: true, stateSaveError: saveError)
        }
    }

    public func connect() async throws -> ReadyState {
        let loadedOR = OpenRouterClient.loadConfig(from: options.openRouterConfigURL, env: options.env)
        let shouldStartNew = try sync { () -> Bool in
            try requireOpen()
            openRouterConfig = loadedOR
            rebuildModelCatalogLocked()
            let target = options.stateURL ?? StateStore.stateURL(env: options.env)
            _ = try? StateStore.pruneExpiredConversations(
                retention: retention,
                now: options.now(),
                stateURL: target,
                env: options.env
            )
            let state = StateStore.load(from: options.stateURL, env: options.env)

            if models.isEmpty {
                if let state {
                    model = state.model
                    conversation = ConversationContinuity(restoring: state)
                } else {
                    model = ""
                    conversation = ConversationContinuity()
                }
                return false
            }

            if let state, models.contains(where: { $0.model == state.model }) {
                model = state.model
            } else {
                model = Self.defaultModel(from: models)
            }

            guard let state else { return true }
            conversation = ConversationContinuity(restoring: state)
            if state.model != model {
                saveCurrentStateLocked(touchActivity: false)
            }
            return false
        }

        if shouldStartNew {
            return try await newChat()
        }
        return try sync {
            try requireOpen()
            let resumed = conversation.conversationId != nil || !conversation.messages.isEmpty
            return readyStateLocked(resumed: resumed)
        }
    }

    public func reloadOpenRouter() async -> ReadyState {
        let updated = OpenRouterClient.loadConfig(from: options.openRouterConfigURL, env: options.env)
        return sync {
            guard closeTask == nil else { return readyStateLocked() }
            openRouterConfig = updated
            rebuildModelCatalogLocked()
            if !models.isEmpty && !models.contains(where: { $0.model == model }) {
                model = Self.defaultModel(from: models)
                saveCurrentStateLocked(touchActivity: false)
            }
            return readyStateLocked()
        }
    }

    public func newChat() async throws -> ReadyState {
        try sync {
            try requireOpen()
            try ensureIdleLocked()
            conversation = ConversationContinuity()
            resetCitationStateLocked()
            saveCurrentStateLocked(touchActivity: false)
            return readyStateLocked(resumed: false)
        }
    }

    public func selectModel(_ candidate: String) async throws -> ReadyState {
        try sync {
            try requireOpen()
            try ensureIdleLocked()
            guard models.contains(where: { $0.model == candidate }) else {
                throw NSError(domain: "SpeedChat.Client", code: 5, userInfo: [
                    NSLocalizedDescriptionKey: "Selected model is unavailable.",
                ])
            }
            model = candidate
            saveCurrentStateLocked(touchActivity: false)
            return readyStateLocked()
        }
    }

    /// Register a Send before scheduling provider work, so Stop can settle it immediately.
    public func acceptSend(
        _ text: String,
        attachments: [DraftImageAttachment] = [],
        userMessageId: String,
        executionID: UUID
    ) throws {
        try sync {
            try requireOpen()
            try ensureIdleLocked()
            let key = openRouterConfig.key
            guard !key.isEmpty else {
                throw NSError(domain: "SpeedChat.Client", code: 7, userInfo: [
                    NSLocalizedDescriptionKey: "OpenRouter API key is required. Add your key in SpeedChat Settings.",
                ])
            }
            guard !model.isEmpty else {
                throw NSError(domain: "SpeedChat.Client", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: "Chat is not ready.",
                ])
            }
            var savedAttachments = [ImageAttachment]()
            if !attachments.isEmpty {
                let cid = conversation.conversationId ?? UUID().uuidString.lowercased()
                conversation.conversationId = cid
                savedAttachments.reserveCapacity(attachments.count)
                for item in attachments {
                    let saved = try StateStore.saveAttachment(
                        item,
                        conversationId: cid,
                        stateURL: options.stateURL,
                        env: options.env
                    )
                    savedAttachments.append(saved)
                }
            }
            let user = ChatMessage(
                id: userMessageId,
                role: "user",
                text: text,
                attachments: savedAttachments
            )
            activeExecution = ActiveExecution(
                id: executionID,
                pendingSend: PendingSend(model: model, openRouterKey: key),
                openRouter: OpenRouterReply()
            )
            resetCitationStateLocked()
            conversation.messages.append(user)
        }
    }

    public func send(
        _ text: String,
        attachments: [DraftImageAttachment] = [],
        userMessageId: String = UUID().uuidString.lowercased()
    ) async throws {
        let executionID = UUID()
        try acceptSend(text, attachments: attachments, userMessageId: userMessageId, executionID: executionID)
        try await startSend(executionID: executionID)
    }

    /// Register an in-place Retry for an existing failed user message without duplicating it.
    public func acceptRetry(userMessageId: String, executionID: UUID) throws {
        try sync {
            try requireOpen()
            try ensureIdleLocked()
            let key = openRouterConfig.key
            guard !key.isEmpty else {
                throw NSError(domain: "SpeedChat.Client", code: 7, userInfo: [
                    NSLocalizedDescriptionKey: "OpenRouter API key is required. Add your key in SpeedChat Settings.",
                ])
            }
            guard !model.isEmpty else {
                throw NSError(domain: "SpeedChat.Client", code: 6, userInfo: [
                    NSLocalizedDescriptionKey: "Chat is not ready.",
                ])
            }
            guard conversation.messages.last?.id == userMessageId,
                  conversation.messages.last?.role == "user" else {
                throw NSError(domain: "SpeedChat.Client", code: 14, userInfo: [
                    NSLocalizedDescriptionKey: "There is no failed message to retry.",
                ])
            }
            activeExecution = ActiveExecution(
                id: executionID,
                pendingSend: PendingSend(model: model, openRouterKey: key),
                openRouter: OpenRouterReply()
            )
            resetCitationStateLocked()
        }
    }

    public func retry(userMessageId: String) async throws {
        let executionID = UUID()
        try acceptRetry(userMessageId: userMessageId, executionID: executionID)
        try await startSend(executionID: executionID)
    }

    public func startSend(executionID: UUID) async throws {
        let pending = sync { () -> PendingSend? in
            guard activeExecution?.id == executionID, let pending = activeExecution?.pendingSend else { return nil }
            activeExecution?.pendingSend = nil
            return pending
        }
        guard let pending else { return }

        sync {
            guard activeExecution?.id == executionID else { return }
            let snapshot = conversation.messages
            let snapshotConversationId = conversation.conversationId
            activeExecution?.openRouter.task = Task { [weak self] in
                await self?.runOpenRouterTurn(
                    executionID: executionID,
                    model: pending.model,
                    key: pending.openRouterKey,
                    conversationId: snapshotConversationId,
                    messages: snapshot
                )
            }
        }
    }

    private func emitTurnEvent(_ event: BridgeEvent, executionID: UUID, fallback: () -> Void) {
        if let onTurnEvent {
            var scopedEvent = event
            scopedEvent.executionID = executionID
            onTurnEvent(scopedEvent)
        } else {
            fallback()
        }
    }

    private func runOpenRouterTurn(
        executionID: UUID,
        model: String,
        key: String,
        conversationId: String?,
        messages snapshot: [ChatMessage]
    ) async {
        guard sync({ activeExecution?.id == executionID }) else { return }
        do {
            let stateURL = options.stateURL
            let env = options.env
            let attachmentLoader: (@Sendable (ImageAttachment) -> Data?)?
            if let cid = conversationId {
                attachmentLoader = { attachment in
                    StateStore.loadAttachmentData(
                        conversationId: cid,
                        attachment: attachment,
                        stateURL: stateURL,
                        env: env
                    )
                }
            } else {
                attachmentLoader = nil
            }
            var streamOptions = OpenRouterStreamOptions(
                key: key,
                model: model,
                instructions: ChatPrompt.instructions,
                messages: snapshot,
                onDelta: { [weak self] rawDelta in
                    guard let self else { return }
                    self.sync {
                        guard self.activeExecution?.id == executionID,
                              let itemId = self.activeExecution?.openRouter.itemId else { return }
                        self.activeExecution?.openRouter.streamedText += rawDelta
                        let citationDelta = self.citationStream.push(rawDelta, sources: self.orderedCitations())
                        let delta = self.linkStream.push(citationDelta)
                        guard !delta.isEmpty else { return }
                        self.emitTurnEvent(BridgeEvent(type: "delta", itemId: itemId, delta: delta), executionID: executionID) {
                            self.onDelta?(delta, itemId)
                        }
                    }
                },
                onSearching: { [weak self] in
                    guard let self else { return }
                    self.sync {
                        guard self.activeExecution?.id == executionID else { return }
                        self.emitTurnEvent(BridgeEvent(type: "searching"), executionID: executionID) {
                            self.onSearching?()
                        }
                    }
                },
                onCitation: { [weak self] source in
                    guard let self else { return }
                    self.sync {
                        guard self.activeExecution?.id == executionID else { return }
                        self.recordCitation(source)
                    }
                },
                onReasoning: { [weak self] reasoning in
                    guard let self else { return }
                    self.sync {
                        guard self.activeExecution?.id == executionID else { return }
                        self.activeExecution?.openRouter.reasoning = reasoning.isEmpty ? nil : reasoning
                    }
                },
                fetch: options.openRouterFetch,
                attachmentDataLoader: attachmentLoader
            )
            streamOptions.dispatch = { [weak self] request, fetch in
                guard let self else { throw CancellationError() }
                return try self.sync {
                    guard self.activeExecution?.id == executionID else { throw CancellationError() }
                    let task = Task {
                        try Task.checkCancellation()
                        return try await fetch(request)
                    }
                    self.activeExecution?.openRouter.request = task
                    return task
                }
            }
            let fullText = try await OpenRouterClient.streamTurn(streamOptions)
            sync { finishOpenRouterTurn(executionID: executionID, outcome: .completed(fullText)) }
        } catch is CancellationError {
            sync { finishOpenRouterTurn(executionID: executionID, outcome: .stopped) }
        } catch {
            sync { finishOpenRouterTurn(executionID: executionID, outcome: .failed(error)) }
        }
    }

    private enum OpenRouterOutcome {
        case completed(String)
        case stopped
        case failed(Error)
    }

    // The caller holds the lock. Only the first terminal action can take the active reply.
    private func finishOpenRouterTurn(executionID: UUID, outcome: OpenRouterOutcome) {
        guard activeExecution?.id == executionID, let reply = activeExecution?.openRouter else { return }
        activeExecution = nil

        let rawText: String
        let reasoning: String?
        switch outcome {
        case .completed(let fullText):
            rawText = fullText.isEmpty ? reply.streamedText : fullText
            reasoning = reply.reasoning
        case .stopped:
            reply.request?.cancel()
            reply.task?.cancel()
            rawText = reply.streamedText
            reasoning = nil
        case .failed(let error):
            emitTurnEvent(
                BridgeEvent(
                    type: "error",
                    conversationId: conversation.conversationId,
                    message: StateStore.friendlyError(error),
                    busy: false
                ),
                executionID: executionID
            ) {
                onError?(error)
            }
            return
        }

        let text = RenderNormalizer.normalizeAssistantText(rawText, sources: orderedCitations())
        if !text.isEmpty {
            conversation.messages.append(ChatMessage(id: reply.itemId, role: "assistant", text: text, reasoning: reasoning))
        }
        let saveWarning: String?
        do {
            try conversation.save(model: model, to: options.stateURL, env: options.env, now: options.now(), touchActivity: true)
            saveWarning = nil
        } catch {
            saveWarning = "Couldn’t save this turn locally. It may be missing after reopening."
        }
        guard closeTask == nil else { return }
        if !text.isEmpty {
            emitTurnEvent(BridgeEvent(type: "message", itemId: reply.itemId, text: text), executionID: executionID) {
                onMessage?(reply.itemId, text)
            }
        } else if !reply.streamedText.isEmpty {
            emitTurnEvent(BridgeEvent(type: "replyPlaceholderRemoved", itemId: reply.itemId), executionID: executionID) {}
        }
        emitTurnEvent(BridgeEvent(type: "done", conversationId: conversation.conversationId, stateSaveError: saveWarning), executionID: executionID) {
            onDone?()
        }
    }

    /// Record Stop synchronously and settle the active OpenRouter turn immediately.
    public func requestStop(executionID: UUID? = nil) {
        sync {
            guard let execution = activeExecution, executionID == nil || execution.id == executionID else { return }
            finishOpenRouterTurn(executionID: execution.id, outcome: .stopped)
        }
    }

    public func interrupt() async {
        requestStop()
    }

    /// Settle accepted content and retire this client before the bridge releases its command queue.
    public func beginClose() -> Task<Void, Never> {
        sync {
            if let closeTask { return closeTask }
            let teardown = Task {}
            closeTask = teardown
            if let executionID = activeExecution?.id {
                finishOpenRouterTurn(executionID: executionID, outcome: .stopped)
            }
            activeExecution = nil
            return teardown
        }
    }

    public func close() async {
        await beginClose().value
    }
}
