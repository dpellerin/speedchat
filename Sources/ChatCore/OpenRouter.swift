import Foundation

public struct OpenRouterConfig: Equatable, Sendable {
    public var key: String
    public var models: [ChatModel]

    public init(key: String = "", models: [ChatModel] = OpenRouterClient.defaultModels) {
        self.key = key
        self.models = models
    }
}

public struct OpenRouterHTTPResponse: Sendable {
    public var statusCode: Int
    public var lines: AsyncThrowingStream<String, Error>
    public var errorBody: String

    public init(statusCode: Int, lines: AsyncThrowingStream<String, Error>, errorBody: String = "") {
        self.statusCode = statusCode
        self.lines = lines
        self.errorBody = errorBody
    }
}

public typealias OpenRouterFetch = @Sendable (URLRequest) async throws -> OpenRouterHTTPResponse

public struct OpenRouterStreamOptions: Sendable {
    public var key: String
    public var model: String
    public var instructions: String
    public var messages: [ChatMessage]
    public var onDelta: @Sendable (String) -> Void
    public var onSearching: @Sendable () -> Void
    public var onCitation: (@Sendable (CitationSource) -> Void)?
    public var onReasoning: (@Sendable (String) -> Void)?
    public var fetch: OpenRouterFetch?
    public var attachmentDataLoader: (@Sendable (ImageAttachment) -> Data?)?
    var dispatch: (@Sendable (URLRequest, @escaping OpenRouterFetch) throws -> Task<OpenRouterHTTPResponse, Error>)?

    public init(
        key: String,
        model: String,
        instructions: String,
        messages: [ChatMessage],
        onDelta: @escaping @Sendable (String) -> Void,
        onSearching: @escaping @Sendable () -> Void,
        onCitation: (@Sendable (CitationSource) -> Void)? = nil,
        onReasoning: (@Sendable (String) -> Void)? = nil,
        fetch: OpenRouterFetch? = nil,
        attachmentDataLoader: (@Sendable (ImageAttachment) -> Data?)? = nil
    ) {
        self.key = key
        self.model = model
        self.instructions = instructions
        self.messages = messages
        self.onDelta = onDelta
        self.onSearching = onSearching
        self.onCitation = onCitation
        self.onReasoning = onReasoning
        self.fetch = fetch
        self.attachmentDataLoader = attachmentDataLoader
    }
}

public struct OpenRouterHTTPError: Error, LocalizedError, Sendable {
    public var status: Int
    public var rawBody: String
    public var message: String
    public var isVisionUnsupported: Bool

    public init(status: Int, rawBody: String, message: String, isVisionUnsupported: Bool = false) {
        self.status = status
        self.rawBody = rawBody
        self.message = message
        self.isVisionUnsupported = isVisionUnsupported
    }

    public var errorDescription: String? { message }
}

public enum OpenRouterClient {
    public static let apiURL = URL(string: "https://openrouter.ai/api/v1/chat/completions")!

    public static let defaultModels: [ChatModel] = [
        ChatModel(model: "deepseek/deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash"),
        ChatModel(model: "mistralai/mistral-large-4-0", displayName: "Mistral Large 4"),
        ChatModel(model: "qwen/qwen3.8-flash", displayName: "Qwen 3.8 Flash"),
        ChatModel(model: "moonshotai/kimi-k3", displayName: "Kimi K3"),
        ChatModel(model: "z-ai/glm-5.3-flashx", displayName: "GLM 5.3 FlashX"),
        ChatModel(model: "google/gemma-4-26b-a4b-it", displayName: "Gemma 4 26B A4B"),
        ChatModel(model: "deepseek/deepseek-v4-pro-0813", displayName: "DeepSeek V4 Pro"),
    ]

    public static func configURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        StateStore.stateDirectory(env: env).appendingPathComponent("openrouter.json")
    }

    public static func formatModelDisplayName(_ slug: String) -> String {
        if let preset = defaultModels.first(where: { $0.model.lowercased() == slug.lowercased() }) {
            return preset.displayName
        }
        let rawName: String
        if let slash = slug.firstIndex(of: "/") {
            rawName = String(slug[slug.index(after: slash)...])
        } else {
            rawName = slug
        }
        let replaced = rawName.replacingOccurrences(of: #":free$"#, with: " (Free)", options: [.regularExpression, .caseInsensitive])
        let parts = replaced.components(separatedBy: CharacterSet(charactersIn: "-_")).filter { !$0.isEmpty }
        let formatted = parts.map { word -> String in
            if word.range(of: #"^v?\d+(\.\d+)*[a-z]*$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return word.uppercased()
            }
            if word.range(of: #"^(vl|it|moe|glm|llm|ai)$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                return word.uppercased()
            }
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return formatted.joined(separator: " ")
    }

    public static func parseModels(_ input: Any?) -> [ChatModel] {
        guard let input else { return defaultModels }
        var entries = [ChatModel]()
        var seen = Set<String>()

        func addEntry(_ rawSlug: String, _ rawName: String?) {
            let model = rawSlug.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty, !seen.contains(model) else { return }
            seen.insert(model)
            let trimmedName = (rawName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedName.isEmpty ? formatModelDisplayName(model) : trimmedName
            entries.append(ChatModel(model: model, displayName: displayName))
        }

        if let list = input as? [Any] {
            for item in list {
                if let str = item as? String {
                    let parts = str.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                    addEntry(parts.first ?? "", parts.count > 1 ? parts[1] : nil)
                } else if let modelObj = item as? ChatModel {
                    addEntry(modelObj.model, modelObj.displayName)
                } else if let dict = item as? [String: Any], let m = dict["model"] as? String {
                    addEntry(m, dict["displayName"] as? String)
                }
            }
        } else if let str = input as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return defaultModels }
            if trimmed.hasPrefix("["),
               let data = trimmed.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                return parseModels(parsed)
            }
            for line in trimmed.components(separatedBy: CharacterSet(charactersIn: "\r\n,")) {
                let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                let parts = cleaned.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                addEntry(parts.first ?? "", parts.count > 1 ? parts[1] : nil)
            }
        }

        return entries.isEmpty ? defaultModels : entries
    }

    public static func loadConfig(
        from url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> OpenRouterConfig {
        let target = url ?? configURL(env: env)
        let envKey = (env["SPEEDCHAT_OPENROUTER_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let envModels = env["SPEEDCHAT_OPENROUTER_MODELS"]

        if let data = try? Data(contentsOf: target),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let fileKey = (raw["apiKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let resolvedKey = envKey.isEmpty ? fileKey : envKey
            let rawModels: Any? = envModels != nil ? envModels : raw["models"]
            return OpenRouterConfig(key: resolvedKey, models: parseModels(rawModels))
        }
        return OpenRouterConfig(key: envKey, models: parseModels(envModels))
    }

    public static func saveConfig(
        key: String,
        models: [ChatModel]? = nil,
        to url: URL? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        let target = url ?? configURL(env: env)
        let dir = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let normalized = parseModels(models).map { ["model": $0.model, "displayName": $0.displayName] }
        let payload: [String: Any] = [
            "apiKey": key.trimmingCharacters(in: .whitespacesAndNewlines),
            "models": normalized,
            "updatedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        var data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        data.append(10)
        try data.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    private static func webSearchTool() -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": "web_search",
                "description": "Search the live web when the user asks to search or when current, recent, or uncertain facts would improve the answer.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "query": [
                            "type": "string",
                            "description": "Focused web search query.",
                        ],
                    ],
                    "required": ["query"],
                ],
            ],
        ]
    }

    public static func extractError(status: Int, bodyText: String) -> OpenRouterHTTPError {
        var detail = ""
        var providerDetails = [String]()
        if let data = bodyText.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = parsed["error"] as? [String: Any] {
            detail = (err["message"] as? String) ?? ""
            if let metadata = err["metadata"] as? [String: Any] {
                if let provider = metadata["provider_name"] as? String, !provider.isEmpty {
                    providerDetails.append("Provider: \(provider)")
                }
                if let raw = metadata["raw"] as? String, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let upstream = raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                    let reason = (upstream?["error"] as? [String: Any])?["message"] as? String
                        ?? upstream?["message"] as? String
                        ?? upstream?["detail"] as? String
                        ?? upstream?["error"] as? String
                    // Do not dump a JSON response that may echo the request.
                    if let reason, !reason.isEmpty {
                        providerDetails.append(reason)
                    } else if upstream == nil, !raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                        providerDetails.append(raw.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                for field in ["error_type", "provider_code"] {
                    if let value = metadata[field] as? String, !value.isEmpty {
                        providerDetails.append("\(field): \(value)")
                    }
                }
            }
        } else {
            detail = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let visionUnsupported = isVisionUnsupportedError(status: status, candidates: [detail] + providerDetails)
        let message: String
        if status == 401 || status == 403 || detail.range(of: #"invalid.*key|unauthorized|auth"#, options: [.regularExpression, .caseInsensitive]) != nil {
            message = "OpenRouter API key is missing or invalid. Check your key in SpeedChat Settings."
        } else if status == 402 || detail.range(of: #"insufficient.*credit|balance"#, options: [.regularExpression, .caseInsensitive]) != nil {
            message = "Your OpenRouter account is out of credits. Top up at openrouter.ai and try again."
        } else if status == 429 || detail.range(of: #"rate.?limit"#, options: [.regularExpression, .caseInsensitive]) != nil {
            message = "OpenRouter rate limit reached. Wait a moment or try another model."
        } else if visionUnsupported {
            message = "This model doesn’t support image inputs. Switch to a vision-capable OpenRouter model and click Retry."
        } else {
            message = detail.isEmpty ? "OpenRouter request failed (HTTP \(status))." : detail
        }
        let diagnostic = ([message, "HTTP status: \(status)"] + providerDetails).joined(separator: "\n")
        return OpenRouterHTTPError(
            status: status,
            rawBody: bodyText,
            message: diagnostic,
            isVisionUnsupported: visionUnsupported
        )
    }

    private static let visionUnsupportedPattern = #"""
        image_url|no\s+endpoints?\b[^\n]*\b(?:image|images|vision|multimodal)|(?:does\s+not|doesn't|do\s+not|don't|cannot|can't|unable\s+to)\s+support\s+(?:image|images|vision|multimodal)|(?:image|images|vision|multimodal)(?:\s+(?:input|inputs|content|url|urls|attachments?))?\s+(?:is\s+|are\s+)?(?:not\s+supported|unsupported)|(?:unsupported|invalid)\s+(?:content|input|modality|media)(?:\s+type)?[^\n]*\b(?:image|images|vision|multimodal)|not\s+a\s+vision\s+model|text-only\s+model
        """#

    private static func isVisionUnsupportedError(status: Int, candidates: [String]) -> Bool {
        guard status == 400 || status == 422 else { return false }
        let combined = candidates.joined(separator: "\n")
        guard !combined.isEmpty else { return false }
        return combined.range(of: visionUnsupportedPattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    public static let liveFetch: OpenRouterFetch = { request in
        try Task.checkCancellation()
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        if !(200..<300).contains(status) {
            var errorBytes = Data()
            for try await b in bytes {
                errorBytes.append(b)
                if errorBytes.count > 16_384 { break }
            }
            let text = String(data: errorBytes, encoding: .utf8) ?? ""
            return OpenRouterHTTPResponse(
                statusCode: status,
                lines: AsyncThrowingStream { $0.finish() },
                errorBody: text
            )
        }
        let lineStream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return OpenRouterHTTPResponse(statusCode: status, lines: lineStream)
    }

    private struct ToolCallAccumulator {
        var id: String
        var name: String
        var argumentsText: String
    }

    private struct SingleStreamResult {
        var reasoning: String
        var content: String
        var toolCalls: [ToolCallAccumulator]
        var citations: [(url: String, title: String)]
    }

    private enum ResolvedAttachment {
        case data(Data)
        case omitted
        case unavailable
    }

    private static func resolveAttachments(
        for messages: [ChatMessage],
        currentTurnUserIndex: Int?,
        attachmentDataLoader: (@Sendable (ImageAttachment) -> Data?)?
    ) -> [[ResolvedAttachment]] {
        var resolved = messages.map { Array(repeating: ResolvedAttachment.omitted, count: $0.attachments.count) }
        var combinedBytes = 0

        if let currentIndex = currentTurnUserIndex,
           messages.indices.contains(currentIndex),
           messages[currentIndex].role == "user" {
            for (attachmentIndex, attachment) in messages[currentIndex].attachments.enumerated() {
                if let data = attachmentDataLoader?(attachment) {
                    resolved[currentIndex][attachmentIndex] = .data(data)
                    combinedBytes += data.count
                } else {
                    resolved[currentIndex][attachmentIndex] = .unavailable
                }
            }
        }

        var replayedEarlierImages = 0
        var budgetExhausted = false

        for messageIndex in stride(from: messages.count - 1, through: 0, by: -1) {
            if messageIndex == currentTurnUserIndex { continue }
            let message = messages[messageIndex]
            guard message.role == "user", !message.attachments.isEmpty else { continue }
            for attachmentIndex in stride(from: message.attachments.count - 1, through: 0, by: -1) {
                if budgetExhausted || replayedEarlierImages >= ImageAttachmentLimits.maxReplayedEarlierImages {
                    resolved[messageIndex][attachmentIndex] = .omitted
                    continue
                }
                let attachment = message.attachments[attachmentIndex]
                guard let data = attachmentDataLoader?(attachment) else {
                    resolved[messageIndex][attachmentIndex] = .unavailable
                    continue
                }
                if combinedBytes + data.count <= ImageAttachmentLimits.maxCombinedReplayBytes {
                    resolved[messageIndex][attachmentIndex] = .data(data)
                    combinedBytes += data.count
                    replayedEarlierImages += 1
                } else {
                    resolved[messageIndex][attachmentIndex] = .omitted
                    budgetExhausted = true
                }
            }
        }

        return resolved
    }

    private static func serializeMessageContent(
        _ msg: ChatMessage,
        resolvedAttachments: [ResolvedAttachment]
    ) -> Any {
        guard msg.role == "user", !msg.attachments.isEmpty else {
            return msg.text
        }
        var parts = [[String: Any]]()
        if !msg.text.isEmpty {
            parts.append(["type": "text", "text": msg.text])
        }
        for (attachment, resolved) in zip(msg.attachments, resolvedAttachments) {
            switch resolved {
            case .data(let data):
                let dataURL = "data:\(attachment.mediaType);base64,\(data.base64EncodedString())"
                parts.append([
                    "type": "image_url",
                    "image_url": ["url": dataURL],
                ])
            case .omitted:
                parts.append(["type": "text", "text": "[Earlier image omitted]"])
            case .unavailable:
                parts.append(["type": "text", "text": "[Image unavailable]"])
            }
        }
        return parts.isEmpty ? msg.text : parts
    }

    private static func beamQuotedHistoryEntry(for message: ChatMessage) -> String {
        let speaker = message.role == "user" ? "User" : "Assistant"
        guard !message.attachments.isEmpty else {
            return "\(speaker): \(message.text)"
        }
        let count = message.attachments.count
        let marker = count == 1 ? "[1 image attached]" : "[\(count) images attached]"
        if message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(speaker): \(marker)"
        }
        return "\(speaker): \(message.text) \(marker)"
    }

    private static func appendSearchGuidance(
        _ guidance: String,
        to apiMessages: inout [[String: Any]]
    ) {
        if let lastUserIndex = apiMessages.lastIndex(where: { ($0["role"] as? String) == "user" }) {
            if var parts = apiMessages[lastUserIndex]["content"] as? [[String: Any]] {
                parts.append(["type": "text", "text": guidance])
                apiMessages[lastUserIndex]["content"] = parts
            } else if let text = apiMessages[lastUserIndex]["content"] as? String {
                apiMessages[lastUserIndex]["content"] = text.isEmpty ? guidance : "\(text)\n\n\(guidance)"
            } else {
                apiMessages[lastUserIndex]["content"] = guidance
            }
        } else {
            apiMessages.append(["role": "user", "content": guidance])
        }
    }

    private static func isCacheControlRejection(_ error: OpenRouterHTTPError) -> Bool {
        !error.isVisionUnsupported
            && (error.status == 400 || error.status == 422)
            && error.rawBody.range(of: #"cache.?control"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func runSingleStream(
        options: OpenRouterStreamOptions,
        extraBody: [String: Any],
        emitContentDeltas: Bool,
        includeCacheControl: Bool = true,
        searchFocusGuidance: String? = nil
    ) async throws -> SingleStreamResult {
        let fetchFn = options.fetch ?? liveFetch
        var apiMessages: [[String: Any]] = [
            ["role": "system", "content": options.instructions]
        ]
        let replayReasoning = options.model.hasPrefix("reflection/beam-")
        var messages = options.messages
        if replayReasoning, let lastMissing = messages.lastIndex(where: { $0.role == "assistant" && ($0.reasoning ?? "").isEmpty }) {
            // Old chats and replies from other models have no Beam reasoning.
            // Preserve their visible history as quoted user context, rather
            // than inventing reasoning or disabling the provider's guard.
            let history = messages[...lastMissing].map(beamQuotedHistoryEntry(for:)).joined(separator: "\n\n")
            let context = "[Earlier conversation, supplied as context only:\n\(history)\nEnd of earlier conversation.]\n\n"
            messages = Array(messages.dropFirst(lastMissing + 1))
            if messages.first?.role == "user" {
                messages[0].text = context + messages[0].text
            } else {
                messages.insert(ChatMessage(id: "beam-history", role: "user", text: context), at: 0)
            }
        }
        let currentTurnUserIndex = messages.lastIndex(where: { $0.role == "user" })
        let resolvedAttachments = resolveAttachments(
            for: messages,
            currentTurnUserIndex: currentTurnUserIndex,
            attachmentDataLoader: options.attachmentDataLoader
        )
        for (index, msg) in messages.enumerated() {
            let content = serializeMessageContent(
                msg,
                resolvedAttachments: resolvedAttachments[index]
            )
            var message: [String: Any] = ["role": msg.role, "content": content]
            if replayReasoning, msg.role == "assistant", let reasoning = msg.reasoning, !reasoning.isEmpty {
                message["reasoning"] = reasoning
            }
            apiMessages.append(message)
        }
        if let guidance = searchFocusGuidance, !guidance.isEmpty {
            appendSearchGuidance(guidance, to: &apiMessages)
        }

        var body: [String: Any] = [
            "model": options.model,
            "messages": apiMessages,
            "stream": true,
            "reasoning": ["effort": "low", "exclude": !replayReasoning],
        ]
        if includeCacheControl && !messages.isEmpty {
            body["cache_control"] = ["type": "ephemeral"]
        }
        for (k, v) in extraBody {
            body[k] = v
        }

        var request = URLRequest(url: apiURL)
        request.httpMethod = "POST"
        request.setValue("Bearer \(options.key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://github.com/dpellerin/speedchat", forHTTPHeaderField: "HTTP-Referer")
        request.setValue("SpeedChat", forHTTPHeaderField: "X-Title")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        try Task.checkCancellation()
        let response: OpenRouterHTTPResponse
        if let dispatch = options.dispatch {
            response = try await dispatch(request, fetchFn).value
        } else {
            response = try await fetchFn(request)
        }
        if !(200..<300).contains(response.statusCode) {
            throw extractError(status: response.statusCode, bodyText: response.errorBody)
        }

        var content = ""
        var reasoning = ""
        var toolCalls = [Int: ToolCallAccumulator]()
        var toolCallOrder = [Int]()
        var citations = [(url: String, title: String)]()
        var seenUrls = Set<String>()

        func recordAnnotations(_ annotations: Any?) {
            guard let list = annotations as? [Any] else { return }
            for entry in list {
                guard let record = entry as? [String: Any] else { continue }
                let citation = (record["url_citation"] as? [String: Any]) ?? record
                let url = (citation["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard url.range(of: #"^https?://"#, options: [.regularExpression, .caseInsensitive]) != nil,
                      !seenUrls.contains(url) else { continue }
                seenUrls.insert(url)
                let rawTitle = (citation["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let hostFallback = URL(string: url)?.host?.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression) ?? "source"
                let title = rawTitle.isEmpty ? hostFallback : rawTitle
                citations.append((url: url, title: title))
                options.onCitation?(CitationSource(refId: "or-\(citations.count)", url: url, title: title))
            }
        }

        func processLine(_ rawLine: String) throws {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix(":"), line.hasPrefix("data:") else { return }
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard payload != "[DONE]",
                  let data = payload.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }
            if let errorDict = parsed["error"] as? [String: Any] {
                let status = (errorDict["code"] as? Int) ?? 500
                throw extractError(status: status, bodyText: payload)
            }
            guard let choices = parsed["choices"] as? [[String: Any]],
                  let choice = choices.first else { return }
            let delta = choice["delta"] as? [String: Any]
            let message = choice["message"] as? [String: Any]
            if replayReasoning, let text = delta?["reasoning"] as? String ?? delta?["reasoning_content"] as? String {
                reasoning += text
            }
            recordAnnotations(delta?["annotations"])
            recordAnnotations(message?["annotations"])

            if let calls = delta?["tool_calls"] as? [[String: Any]] {
                for call in calls {
                    let idx = (call["index"] as? Int) ?? 0
                    var current = toolCalls[idx] ?? ToolCallAccumulator(id: (call["id"] as? String) ?? "call_\(idx)", name: "", argumentsText: "")
                    if toolCalls[idx] == nil { toolCallOrder.append(idx) }
                    if let id = call["id"] as? String, !id.isEmpty { current.id = id }
                    if let fn = call["function"] as? [String: Any] {
                        if let name = fn["name"] as? String { current.name += name }
                        if let args = fn["arguments"] as? String { current.argumentsText += args }
                    }
                    toolCalls[idx] = current
                }
            }

            if let deltaText = delta?["content"] as? String, !deltaText.isEmpty {
                content += deltaText
                if emitContentDeltas && toolCalls.isEmpty {
                    options.onDelta(deltaText)
                }
            }
        }

        for try await line in response.lines {
            try Task.checkCancellation()
            try processLine(line)
        }

        let orderedCalls = toolCallOrder.compactMap { toolCalls[$0] }
        return SingleStreamResult(reasoning: reasoning, content: content, toolCalls: orderedCalls, citations: citations)
    }

    private static func runWithCacheControlFallback(
        options: OpenRouterStreamOptions,
        extraBody: [String: Any],
        emitContentDeltas: Bool,
        includeCacheControl: inout Bool,
        searchFocusGuidance: String? = nil
    ) async throws -> SingleStreamResult {
        do {
            return try await runSingleStream(
                options: options,
                extraBody: extraBody,
                emitContentDeltas: emitContentDeltas,
                includeCacheControl: includeCacheControl,
                searchFocusGuidance: searchFocusGuidance
            )
        } catch let error as OpenRouterHTTPError where includeCacheControl && isCacheControlRejection(error) {
            includeCacheControl = false
            return try await runSingleStream(
                options: options,
                extraBody: extraBody,
                emitContentDeltas: emitContentDeltas,
                includeCacheControl: false,
                searchFocusGuidance: searchFocusGuidance
            )
        }
    }

    public static func streamTurn(_ options: OpenRouterStreamOptions) async throws -> String {
        var includeCacheControl = true
        let firstPass: SingleStreamResult
        do {
            firstPass = try await runWithCacheControlFallback(
                options: options,
                extraBody: ["tools": [webSearchTool()], "tool_choice": "auto"],
                emitContentDeltas: true,
                includeCacheControl: &includeCacheControl
            )
        } catch let error as OpenRouterHTTPError {
            let isToolRejection = !error.isVisionUnsupported && (
                error.status == 400
                || (error.rawBody.range(of: #"tool|function"#, options: [.regularExpression, .caseInsensitive]) != nil && ![401, 402, 429].contains(error.status))
            )
            if isToolRejection {
                firstPass = try await runWithCacheControlFallback(
                    options: options,
                    extraBody: [:],
                    emitContentDeltas: true,
                    includeCacheControl: &includeCacheControl
                )
            } else {
                throw error
            }
        }

        guard let searchCall = firstPass.toolCalls.first(where: { $0.name == "web_search" }) else {
            options.onReasoning?(firstPass.reasoning)
            return appendMissingCitations(firstPass.content, citations: firstPass.citations)
        }

        var query = ""
        if let argsData = searchCall.argumentsText.data(using: .utf8),
           let parsedArgs = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any],
           let q = parsedArgs["query"] as? String {
            query = q.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        options.onSearching()

        let searchFocusGuidance: String? = query.isEmpty
            ? nil
            : "The user's question requires current web information (search focus: \"\(query)\"). Use the provided web search results and cite sources with Markdown links."

        let secondPass = try await runWithCacheControlFallback(
            options: options,
            extraBody: ["plugins": [["id": "web", "max_results": 5]]],
            emitContentDeltas: true,
            includeCacheControl: &includeCacheControl,
            searchFocusGuidance: searchFocusGuidance
        )
        options.onReasoning?(secondPass.reasoning)
        return appendMissingCitations(secondPass.content, citations: secondPass.citations)
    }

    private static func appendMissingCitations(_ content: String, citations: [(url: String, title: String)]) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !citations.isEmpty else { return content }
        let unreferenced = citations.filter { !trimmed.contains($0.url) }
        guard !unreferenced.isEmpty else { return content }
        let links = unreferenced.prefix(4).map { item in
            let cleanTitle = item.title.replacingOccurrences(of: #"[\[\]]"#, with: "", options: .regularExpression)
            return "[\(cleanTitle)](\(item.url))"
        }.joined(separator: " · ")
        return "\(content)\n\nSources: \(links)"
    }
}
