import Foundation
import ChatCore

enum BridgeCommand: Equatable, Sendable {
    case send(text: String, attachments: [DraftImageAttachment] = [], itemId: String? = nil, executionID: UUID? = nil)
    case retry(itemId: String, executionID: UUID? = nil)
    case newChat
    case selectModel(String)
    case reloadConfig
    case listHistory(query: String = "")
    case openConversation(conversationId: String, scrollToMessageId: String? = nil)
    case deleteConversation(conversationId: String, query: String = "")
    case applyRetention(HistoryRetention, query: String = "")
    case clearHistory
    case interrupt(executionID: UUID? = nil)
    case close
}

protocol ChatBackend: AnyObject, Sendable {
    func start(options: ChatClientOptions, onEvent: @escaping @Sendable (BridgeEvent) -> Void)
    func send(_ command: BridgeCommand)
    func close(completion: (@Sendable () -> Void)?)
}

/// In-process native chat backend that drives `ChatClient` and coalesces streaming token deltas at ~60fps (16ms).
final class BridgeProcess: ChatBackend, @unchecked Sendable {
    typealias TurnOperation = @Sendable () async -> Void

    private let launchTurn: @Sendable (@escaping TurnOperation) -> Void
    private let queue = DispatchQueue(label: "SpeedChat.bridge", qos: .userInitiated)
    private var client: ChatClient?
    private var closing = false
    private var closeCallbacks: [@Sendable () -> Void]?
    private var onEvent: (@Sendable (BridgeEvent) -> Void)?
    private var turnStartedAt: Date?
    private var firstTokenSeen = false
    private var activeExecutionID: UUID?
    private var pendingDelta: BridgeEvent?
    private var deltaTimer: DispatchWorkItem?

    init(launchTurn: @escaping @Sendable (@escaping TurnOperation) -> Void = { operation in
        Task { await operation() }
    }) {
        self.launchTurn = launchTurn
    }

    func start(
        options: ChatClientOptions = ChatClientOptions(),
        onEvent: @escaping @Sendable (BridgeEvent) -> Void
    ) {
        queue.async { [self] in
            guard !closing, client == nil else { return }
            self.onEvent = onEvent
            let chatClient = ChatClient(options: options)
            self.client = chatClient

            chatClient.onTurnEvent = { [weak self] event in
                self?.enqueueReplyEvent(event)
            }

            Task { [weak self] in
                do {
                    let ready = try await chatClient.connect()
                    self?.queue.async { [weak self] in
                        guard let self, !self.closing else { return }
                        let notice = (ready.resumed && !ready.messages.isEmpty) ? "Resumed previous chat" : "Ready"
                        self.emitReady(ready, onlineNotice: notice)
                    }
                } catch {
                    self?.queue.async { [weak self] in
                        guard let self, !self.closing else { return }
                        self.onEvent?(BridgeEvent(type: "error", message: StateStore.friendlyError(error), busy: false))
                    }
                }
            }
        }
    }

    private func enqueueReplyEvent(_ event: BridgeEvent) {
        queue.async { [weak self] in
            self?.receiveReplyEvent(event)
        }
    }

    private func receiveReplyEvent(_ event: BridgeEvent) {
        guard !closing, event.executionID == nil || event.executionID == activeExecutionID else { return }
        if event.type == "delta" {
            if let pending = pendingDelta,
               pending.itemId != event.itemId || pending.executionID != event.executionID {
                flushDelta()
            }
            if let pending = pendingDelta {
                pendingDelta?.delta = (pending.delta ?? "") + (event.delta ?? "")
            } else {
                pendingDelta = event
            }
            if deltaTimer == nil {
                let work = DispatchWorkItem { [weak self] in self?.flushDelta() }
                deltaTimer = work
                queue.asyncAfter(deadline: .now() + .milliseconds(16), execute: work)
            }
            return
        }

        switch event.type {
        case "message", "replyPlaceholderRemoved", "error", "done":
            flushDelta()
        default:
            break
        }
        if event.type == "done" {
            emitMetric("response", executionID: event.executionID)
        }
        if event.type == "done" || (event.type == "error" && event.busy != true) {
            activeExecutionID = nil
        }
        onEvent?(event)
    }

    private func emitReady(
        _ ready: ReadyState,
        onlineNotice: String = "Ready",
        clearedActiveConversation: Bool? = nil,
        scrollToMessageId: String? = nil
    ) {
        if !ready.openRouterConfigured {
            onEvent?(BridgeEvent(
                type: "unconfigured",
                conversationId: ready.conversationId,
                messages: ready.messages,
                models: [],
                model: ready.model,
                notice: ChatSession.unconfiguredNotice,
                stateSaveError: ready.stateSaveError,
                clearedActiveConversation: clearedActiveConversation,
                scrollToMessageId: scrollToMessageId
            ))
            return
        }
        onEvent?(BridgeEvent(
            type: "ready",
            conversationId: ready.conversationId,
            messages: ready.messages,
            models: ready.models,
            model: ready.model,
            notice: onlineNotice,
            stateSaveError: ready.stateSaveError,
            clearedActiveConversation: clearedActiveConversation,
            scrollToMessageId: scrollToMessageId
        ))
    }

    private func emitError(
        _ error: Error,
        client chatClient: ChatClient,
        executionID: UUID? = nil,
        retryable: Bool? = nil
    ) {
        onEvent?(BridgeEvent(
            type: "error",
            message: StateStore.friendlyError(error),
            busy: chatClient.busy,
            retryable: retryable,
            executionID: executionID
        ))
    }

    private func launchAcceptedTurn(executionID: UUID, client chatClient: ChatClient) {
        activeExecutionID = executionID
        turnStartedAt = Date()
        firstTokenSeen = false
        launchTurn {
            try? await chatClient.startSend(executionID: executionID)
        }
    }

    private func emitMetric(_ name: String, executionID: UUID? = nil) {
        guard let started = turnStartedAt else { return }
        let ms = max(0, round(Date().timeIntervalSince(started) * 1000))
        onEvent?(BridgeEvent(type: "metric", name: name, durationMs: ms, executionID: executionID))
    }

    private func flushDelta() {
        deltaTimer?.cancel()
        deltaTimer = nil
        guard let pending = pendingDelta else { return }
        pendingDelta = nil
        if !firstTokenSeen {
            firstTokenSeen = true
            emitMetric("first-token", executionID: pending.executionID)
        }
        onEvent?(pending)
    }

    func send(_ command: BridgeCommand) {
        queue.async { [self] in
            guard !closing, let chatClient = client else { return }
            switch command {
            case let .send(rawText, attachments, itemId, requestedExecutionID):
                let executionID = requestedExecutionID ?? UUID()
                do {
                    let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty || !attachments.isEmpty else { return }
                    let userMessageId = itemId ?? UUID().uuidString.lowercased()
                    try chatClient.acceptSend(text, attachments: attachments, userMessageId: userMessageId, executionID: executionID)
                } catch {
                    emitError(error, client: chatClient, executionID: requestedExecutionID, retryable: false)
                    return
                }
                launchAcceptedTurn(executionID: executionID, client: chatClient)
            case let .retry(itemId, requestedExecutionID):
                let executionID = requestedExecutionID ?? UUID()
                do {
                    try chatClient.acceptRetry(userMessageId: itemId, executionID: executionID)
                } catch {
                    emitError(error, client: chatClient, executionID: requestedExecutionID)
                    return
                }
                launchAcceptedTurn(executionID: executionID, client: chatClient)
            case .newChat:
                Task { [weak self] in
                    do {
                        let ready = try await chatClient.newChat()
                        self?.queue.async { [weak self] in
                            guard let self, !self.closing else { return }
                            self.emitReady(ready, onlineNotice: "New chat")
                        }
                    } catch {
                        self?.queue.async { [weak self] in
                            guard let self, !self.closing else { return }
                            self.emitError(error, client: chatClient)
                        }
                    }
                }
            case let .selectModel(model):
                Task { [weak self] in
                    do {
                        let ready = try await chatClient.selectModel(model)
                        self?.queue.async { [weak self] in
                            guard let self, !self.closing else { return }
                            self.onEvent?(BridgeEvent(type: "modelSelected", model: ready.model))
                        }
                    } catch {
                        self?.queue.async { [weak self] in
                            guard let self, !self.closing else { return }
                            self.emitError(error, client: chatClient)
                        }
                    }
                }
            case .reloadConfig:
                Task { [weak self] in
                    let ready = await chatClient.reloadOpenRouter()
                    self?.queue.async { [weak self] in
                        guard let self, !self.closing else { return }
                        self.onEvent?(BridgeEvent(
                            type: "modelsUpdated",
                            models: ready.models,
                            model: ready.model,
                            notice: ready.openRouterConfigured ? "Ready" : ChatSession.unconfiguredNotice
                        ))
                    }
                }
            case let .listHistory(query):
                let entries = chatClient.listHistory(query: query)
                onEvent?(BridgeEvent(type: "history", history: entries, query: query))
            case let .openConversation(id, rawScrollToMessageId):
                guard !id.isEmpty else { return }
                let scrollToMessageId = rawScrollToMessageId.flatMap { $0.isEmpty ? nil : $0 }
                do {
                    let ready = try chatClient.openConversation(id: id)
                    emitReady(ready, scrollToMessageId: scrollToMessageId)
                } catch {
                    emitError(error, client: chatClient)
                }
            case let .deleteConversation(id, query):
                guard !id.isEmpty else { return }
                do {
                    let result = try chatClient.deleteConversation(id: id)
                    if result.clearedActiveConversation, let ready = result.readyState {
                        emitReady(ready, onlineNotice: "New chat", clearedActiveConversation: true)
                    }
                    onEvent?(BridgeEvent(
                        type: "history",
                        history: chatClient.listHistory(query: query),
                        clearedActiveConversation: result.clearedActiveConversation,
                        removedConversationIds: result.removedConversationIds.isEmpty ? nil : result.removedConversationIds,
                        query: query
                    ))
                } catch {
                    emitError(error, client: chatClient)
                }
            case let .applyRetention(policy, query):
                do {
                    let result = try chatClient.applyHistoryRetention(policy)
                    if result.clearedActiveConversation, let ready = result.readyState {
                        emitReady(ready, onlineNotice: "New chat", clearedActiveConversation: true)
                    }
                    onEvent?(BridgeEvent(
                        type: "history",
                        history: chatClient.listHistory(query: query),
                        clearedActiveConversation: result.clearedActiveConversation,
                        removedConversationIds: result.removedConversationIds.isEmpty ? nil : result.removedConversationIds,
                        query: query
                    ))
                } catch {
                    emitError(error, client: chatClient)
                }
            case .clearHistory:
                do {
                    let result = try chatClient.clearHistory()
                    if result.clearedActiveConversation, let ready = result.readyState {
                        emitReady(ready, onlineNotice: "New chat", clearedActiveConversation: true)
                    }
                    onEvent?(BridgeEvent(
                        type: "history",
                        history: [],
                        clearedActiveConversation: result.clearedActiveConversation,
                        removedConversationIds: result.removedConversationIds.isEmpty ? nil : result.removedConversationIds
                    ))
                } catch {
                    emitError(error, client: chatClient)
                }
            case let .interrupt(requestedExecutionID):
                if let executionID = requestedExecutionID ?? activeExecutionID {
                    chatClient.requestStop(executionID: executionID)
                }
            case .close:
                closeOnQueue(completion: nil)
            }
        }
    }

    func close(completion: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in closeOnQueue(completion: completion) }
    }

    private func closeOnQueue(completion: (@Sendable () -> Void)?) {
        if closing {
            guard let completion else { return }
            if closeCallbacks != nil { closeCallbacks?.append(completion) }
            else { completion() }
            return
        }
        closing = true
        onEvent = nil
        pendingDelta = nil
        flushDelta()
        let activeClient = client
        client = nil
        guard let activeClient else {
            completion?()
            return
        }
        closeCallbacks = completion.map { [$0] } ?? []
        let teardown = activeClient.beginClose()
        Task { [self] in
            await teardown.value
            queue.async { [self] in
                let callbacks = closeCallbacks ?? []
                closeCallbacks = nil
                for callback in callbacks { callback() }
            }
        }
    }
}
