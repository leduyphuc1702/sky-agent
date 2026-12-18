import Foundation

struct LLMConfiguration: Equatable, Sendable {
    var baseURL: String
    var apiKey: String
    var model: String

    static let defaultBaseURL = "https://api-cdn.deploy.com/api/v1"
    static let defaultModel = "deepseek-ai/deepseek-v4.1-flash-1214"
    /// Optional key supplied by the local environment. No credential is
    /// bundled with the repository; configure one in Settings → Model or via
    /// `SKYAGENT_API_KEY` / `DEPLOY_API_KEY`.
    static var defaultAPIKey: String {
        let env = ProcessInfo.processInfo.environment
        return (env["SKYAGENT_API_KEY"] ?? env["DEPLOY_API_KEY"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let baseURLKey = "skydive.llmBaseURL"
    static let apiKeyKey = "skydive.llmAPIKey"
    static let modelKey = "skydive.llmModel"

    init(baseURL: String, apiKey: String, model: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    init(defaults: UserDefaults = .standard) {
        let base = (defaults.string(forKey: Self.baseURLKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = (defaults.string(forKey: Self.apiKeyKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (defaults.string(forKey: Self.modelKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.baseURL = base.isEmpty ? Self.defaultBaseURL : base
        self.apiKey = key.isEmpty ? Self.defaultAPIKey : key
        self.model = model.isEmpty ? Self.defaultModel : model
    }

    private var normalizedBase: String {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    var chatCompletionsURL: URL? {
        URL(string: normalizedBase + "/chat/completions")
    }

    var modelsURL: URL? {
        URL(string: normalizedBase + "/models")
    }
}

struct LLMUsage: Equatable, Sendable {
    var promptTokens: Int = 0
    var completionTokens: Int = 0
    var totalTokens: Int = 0
    var cachedTokens: Int = 0
    var reasoningTokens: Int = 0
    var imageTokens: Int = 0
}

struct LLMToolCall: Equatable, Sendable {
    var id: String
    var name: String
    var arguments: String
}

struct LLMCompletion: Sendable {
    var content: String
    var reasoning: String
    var toolCalls: [LLMToolCall]
    var finishReason: String?
    var usage: LLMUsage?
    var latency: TimeInterval
    /// Wall time from sending the request to the first streamed token
    /// (reasoning, content, or tool-call delta).
    var firstTokenLatency: TimeInterval?
    var model: String?
}

/// Incremental SSE delta emitted while a completion is streaming.
struct LLMStreamProgress: Sendable {
    enum Kind: Sendable, Equatable {
        case reasoning
        case content
        case toolCall(index: Int, name: String?)
    }

    var kind: Kind
    var delta: String
    var elapsed: TimeInterval
}

enum LLMClientError: LocalizedError {
    case invalidURL
    case missingAPIKey
    case httpStatus(Int, String)
    case transport(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The model endpoint URL is invalid."
        case .missingAPIKey:
            return "No model API key. Add it in Settings → Model, or run `launchctl setenv SKYAGENT_API_KEY …` and relaunch SkyAgent."
        case .httpStatus(let code, let message):
            return message.isEmpty ? "The model endpoint returned HTTP \(code)." : "HTTP \(code): \(message)"
        case .transport(let message):
            return message
        case .emptyResponse:
            return "The model returned an empty response."
        }
    }
}

/// Minimal streaming chat-completions client for the Deploy gateway.
@MainActor
final class DeployLLMClient {
    let configuration: LLMConfiguration

    private let session: URLSession

    /// One pool shared by every task so DNS/TCP/TLS stays warm between tasks.
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 90
        config.timeoutIntervalForResource = 150
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    init(configuration: LLMConfiguration) {
        self.configuration = configuration
        self.session = Self.sharedSession
    }

    /// Open DNS + TCP + TLS to the gateway before a task needs its first
    /// model call. Best-effort; failures are ignored.
    static func prewarm(configuration: LLMConfiguration) async {
        guard let url = configuration.modelsURL else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        _ = try? await sharedSession.data(for: request)
    }

    // MARK: Models / connection test

    func listModels() async throws -> [String] {
        guard let url = configuration.modelsURL else { throw LLMClientError.invalidURL }
        guard !configuration.apiKey.isEmpty else { throw LLMClientError.missingAPIKey }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw LLMClientError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw LLMClientError.transport("No HTTP response from the model endpoint.")
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw LLMClientError.httpStatus(http.statusCode, Self.extractErrorMessage(body))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object["data"] as? [[String: Any]]
        else {
            throw LLMClientError.emptyResponse
        }
        return models.compactMap { $0["id"] as? String }
    }

    // MARK: Chat completion (SSE streaming, tool calls)

    func complete(
        messages: [[String: Any]],
        tools: [[String: Any]],
        reasoningEffort: String,
        maxTokens: Int = 1400,
        onToolCallReady: ((Int, LLMToolCall) -> Void)? = nil,
        onProgress: ((LLMStreamProgress) -> Void)? = nil
    ) async throws -> LLMCompletion {
        guard let url = configuration.chatCompletionsURL else { throw LLMClientError.invalidURL }
        guard !configuration.apiKey.isEmpty else { throw LLMClientError.missingAPIKey }

        var payload: [String: Any] = [
            "model": configuration.model,
            "messages": messages,
            "tools": tools,
            "tool_choice": "auto",
            "reasoning_effort": reasoningEffort,
            "max_tokens": maxTokens,
            "stream": true
        ]
        payload["temperature"] = 0.2
        payload["stream_options"] = ["include_usage": true]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let started = Date()
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw LLMClientError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw LLMClientError.transport("No HTTP response from the model endpoint.")
        }
        guard (200...299).contains(http.statusCode) else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 4000 { break }
            }
            throw LLMClientError.httpStatus(http.statusCode, Self.extractErrorMessage(body))
        }

        var content = ""
        var reasoning = ""
        var toolCalls: [Int: (id: String, name: String, arguments: String)] = [:]
        var emittedToolIndices = Set<Int>()
        var finishReason: String?
        var usage: LLMUsage?
        var modelName = configuration.model
        var firstTokenAt: Date?
        func markFirstToken() {
            if firstTokenAt == nil { firstTokenAt = Date() }
        }
        /// A tool call is safe to execute as soon as its streamed JSON
        /// arguments are complete: a prefix of a JSON object is never valid,
        /// so a parse success means the call will not grow any further.
        func emitCompletedToolCalls(force: Bool = false) -> Bool {
            guard let onToolCallReady else { return false }
            var emittedAny = false
            for index in toolCalls.keys.sorted() {
                if emittedToolIndices.contains(index) { continue }
                guard let entry = toolCalls[index], !entry.name.isEmpty, Self.isCompleteJSONObject(entry.arguments) else {
                    // Preserve tool-call order while streaming: do not release
                    // a later call ahead of an earlier incomplete one.
                    if !force { break }
                    continue
                }
                emittedToolIndices.insert(index)
                let id = entry.id.isEmpty ? "call-\(index)" : entry.id
                onToolCallReady(index, LLMToolCall(id: id, name: entry.name, arguments: entry.arguments))
                emittedAny = true
            }
            return emittedAny
        }

        do {
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let payloadString = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payloadString.isEmpty { continue }
                if payloadString == "[DONE]" { break }
                guard let data = payloadString.data(using: .utf8),
                      let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                else { continue }

                if let value = object["model"] as? String, !value.isEmpty {
                    modelName = value
                }
                if let usageDict = object["usage"] as? [String: Any] {
                    usage = Self.parseUsage(usageDict)
                }
                guard let choices = object["choices"] as? [[String: Any]],
                      let choice = choices.first
                else { continue }

                if let reason = choice["finish_reason"] as? String {
                    finishReason = reason
                }

                let messageDict = choice["message"] as? [String: Any]
                let deltaDict = choice["delta"] as? [String: Any]
                let streamed = deltaDict ?? messageDict
                guard let streamed else { continue }

                if let value = streamed["reasoning_content"] as? String, !value.isEmpty {
                    markFirstToken()
                    reasoning += value
                    onProgress?(LLMStreamProgress(
                        kind: .reasoning,
                        delta: value,
                        elapsed: Date().timeIntervalSince(started)
                    ))
                }
                if let value = streamed["content"] as? String, !value.isEmpty {
                    markFirstToken()
                    content += value
                    onProgress?(LLMStreamProgress(
                        kind: .content,
                        delta: value,
                        elapsed: Date().timeIntervalSince(started)
                    ))
                }
                if let rawToolCalls = streamed["tool_calls"] as? [[String: Any]] {
                    for raw in rawToolCalls {
                        let index = (raw["index"] as? Int) ?? 0
                        var entry = toolCalls[index] ?? (id: "", name: "", arguments: "")
                        if let id = raw["id"] as? String, !id.isEmpty {
                            entry.id = id
                        }
                        var progressDelta = ""
                        var progressName: String?
                        if let function = raw["function"] as? [String: Any] {
                            if let name = function["name"] as? String, !name.isEmpty {
                                entry.name = name
                                progressName = name
                            }
                            if let arguments = function["arguments"] as? String {
                                entry.arguments += arguments
                                progressDelta += arguments
                            }
                        }
                        toolCalls[index] = entry
                        if progressName != nil || !progressDelta.isEmpty {
                            markFirstToken()
                            onProgress?(LLMStreamProgress(
                                kind: .toolCall(index: index, name: progressName ?? entry.name),
                                delta: progressDelta,
                                elapsed: Date().timeIntervalSince(started)
                            ))
                        }
                    }
                    // Let the local executor start a completed call while the
                    // rest of the plan is still arriving over SSE.
                    if emitCompletedToolCalls() {
                        await Task.yield()
                    }
                }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw LLMClientError.transport(error.localizedDescription)
        }
        _ = emitCompletedToolCalls(force: true)

        let collected = toolCalls.keys.sorted().map { index -> LLMToolCall in
            let entry = toolCalls[index]!
            let id = entry.id.isEmpty ? "call-\(index)" : entry.id
            return LLMToolCall(id: id, name: entry.name, arguments: entry.arguments)
        }

        if content.isEmpty && collected.isEmpty && reasoning.isEmpty {
            throw LLMClientError.emptyResponse
        }

        return LLMCompletion(
            content: content,
            reasoning: reasoning,
            toolCalls: collected,
            finishReason: finishReason,
            usage: usage,
            latency: Date().timeIntervalSince(started),
            firstTokenLatency: firstTokenAt.map { $0.timeIntervalSince(started) },
            model: modelName
        )
    }

    // MARK: Parsing helpers

    private static func isCompleteJSONObject(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data)
        else { return false }
        return object is [String: Any]
    }

    private static func parseUsage(_ dict: [String: Any]) -> LLMUsage {
        func int(_ key: String) -> Int {
            if let value = dict[key] as? NSNumber { return value.intValue }
            return 0
        }
        var usage = LLMUsage(
            promptTokens: int("prompt_tokens"),
            completionTokens: int("completion_tokens"),
            totalTokens: int("total_tokens"),
            reasoningTokens: int("reasoning_tokens")
        )
        if let promptDetails = dict["prompt_tokens_details"] as? [String: Any] {
            usage.cachedTokens = (promptDetails["cached_tokens"] as? NSNumber)?.intValue ?? 0
            usage.imageTokens = (promptDetails["image_tokens"] as? NSNumber)?.intValue ?? 0
        }
        if let completionDetails = dict["completion_tokens_details"] as? [String: Any] {
            usage.reasoningTokens = (completionDetails["reasoning_tokens"] as? NSNumber)?.intValue ?? usage.reasoningTokens
        }
        return usage
    }

    private static func extractErrorMessage(_ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any] {
                if let message = error["message"] as? String { return message }
                if let code = error["code"] as? String { return code }
            }
            if let message = object["message"] as? String { return message }
            if let detail = object["detail"] as? String { return detail }
        }
        // Strip SSE framing when the gateway returned an event stream error.
        let lines = trimmed.split(whereSeparator: \.isNewline).map(String.init)
        if let dataLine = lines.first(where: { $0.hasPrefix("data:") }) {
            let payload = dataLine.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if let data = payload.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = object["error"] as? [String: Any],
               let message = error["message"] as? String {
                return message
            }
        }
        return String(trimmed.prefix(300))
    }
}

extension ReasoningEffort {
    /// Map the SkyAgent gauge to Deploy's `reasoning_effort` values.
    var deployReasoningEffort: String {
        switch self {
        case .instant: return "none"
        case .low: return "low"
        case .medium: return "medium"
        case .high, .extraHigh, .max, .pro: return "high"
        }
    }
}
