import Foundation

public typealias AIStream = AsyncThrowingStream<AIEvent, any Error>
public typealias PreparedResponse = @Sendable () -> AIStream

public enum ProviderAuthentication: Sendable { case onDevice, apiKey, chatGPTPlan }

public extension Provider {
    func authentication(useChatGPTPlan: Bool) -> ProviderAuthentication {
        switch self {
        case .apple: .onDevice
        case .openAI: useChatGPTPlan ? .chatGPTPlan : .apiKey
        case .claude, .gemini, .grok: .apiKey
        }
    }

    func modelListRequest(key: String, workspace: String = "") throws -> URLRequest {
        guard let modelsURL else { throw PlainError("This provider has no network endpoint.") }
        guard !key.isEmpty else { throw PlainError("Save an API key first.") }
        var request = URLRequest(url: modelsURL, timeoutInterval: 30)
        request.authenticate(provider: self, key: key, workspace: workspace)
        return request
    }

    func testAPIKey(_ key: String, workspace: String = "") async throws {
        let request = try modelListRequest(key: key, workspace: workspace)
        let (_, response) = try await PrivateHTTP.data(for: request, limit: 2_097_152)
        guard let response = response as? HTTPURLResponse else { throw PlainError("Invalid response.") }
        guard response.statusCode == 200 else { throw HTTPFailure(status: response.statusCode) }
    }
}

public extension URLRequest {
    mutating func authenticate(provider: Provider, key: String, workspace: String) {
        switch provider {
        case .apple: return
        case .gemini: setValue(key, forHTTPHeaderField: "x-goog-api-key")
        case .openAI, .grok: setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .claude:
            setValue(key, forHTTPHeaderField: "x-api-key")
            setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            if !workspace.isEmpty { setValue(workspace, forHTTPHeaderField: "anthropic-workspace-id") }
        }
    }
}

public struct AIRequest: Sendable {
    public static let maximumHistoryBytes = 1_000_000
    public var provider: Provider
    public var model: String
    public var key: String
    public var messages: [ChatMessage]
    public var workspaceID: String
    public var openAIAuthentication: OpenAIAuthentication
    public var maximumOutputTokens: Int
    public init(provider: Provider, model: String, key: String, messages: [ChatMessage], workspaceID: String = "", maximumOutputTokens: Int = 8192, openAIAuthentication: OpenAIAuthentication = .apiKey) {
        self.provider = provider; self.model = model; self.key = key; self.messages = messages
        self.workspaceID = workspaceID
        self.maximumOutputTokens = maximumOutputTokens; self.openAIAuthentication = openAIAuthentication
    }
    public func urlRequest() throws -> URLRequest {
        guard provider != .apple else { throw PlainError("Apple On-Device never creates an HTTP request or uses a cloud fallback.") }
        guard openAIAuthentication != .chatGPTPlan || provider == .openAI else {
            throw PlainError("ChatGPT account credentials can only be used with ChatGPT.")
        }
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PlainError("Add an API key in Settings → Connections.") }
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw PlainError("Choose a model first.") }
        guard (1...8192).contains(maximumOutputTokens) else { throw PlainError("The output token limit must be between 1 and 8192.") }
        let history = messages.filter { $0.provider == provider && $0.complete && !$0.text.isEmpty }
        guard history.reduce(0, { $0 + $1.text.utf8.count }) <= AIRequest.maximumHistoryBytes else {
            throw PlainError("This conversation exceeds the 1 MB request safety limit. Select less text or clear its history.")
        }
        let endpoint: String
        switch provider {
        case .openAI: endpoint = "https://api.openai.com/v1/responses"
        case .grok: endpoint = "https://api.grok.com/v1/responses"
        case .claude: endpoint = "https://api.anthropic.com/v1/messages"
        case .gemini: endpoint = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
        case .apple: throw PlainError("Apple On-Device does not use a cloud endpoint.")
        }
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"; request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let wire = history.map { ["role": $0.role, "content": $0.text] }
        var body: [String: Any] = ["model": model, "stream": true]
        // Google's OpenAI-compatible endpoint uses Bearer, its native model list uses x-goog-api-key.
        if provider == .gemini {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        } else {
            request.authenticate(provider: provider, key: key, workspace: workspaceID)
        }
        if provider == .openAI || provider == .grok {
            body["input"] = wire; body["store"] = false
            if provider == .grok || openAIAuthentication == .apiKey { body["max_output_tokens"] = maximumOutputTokens }
        } else {
            body["messages"] = wire; body["max_tokens"] = maximumOutputTokens
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}

public enum AIEvent: Sendable, Equatable { case text(String), snapshot(String), completed }

/// Assembles SSE frames, including frames with multiple data lines.
public struct AIEventParser: Sendable {
    private var frameBytes = 0
    private var dataLines: [String] = []
    private let provider: Provider?
    public init(provider: Provider? = nil) { self.provider = provider }

    private func geminiEvents(_ object: [String: Any]) throws -> [AIEvent] {
        guard object["error"] == nil, let choices = object["choices"] as? [[String: Any]] else {
            throw PlainError("Gemini could not complete this response. Check model access and quota.")
        }
        guard let choice = choices.first else { return [] } // Usage-only frame
        var events: [AIEvent] = []
        if let delta = choice["delta"] as? [String: Any],
           let text = delta["content"] as? String, !text.isEmpty { events.append(.text(text)) }
        if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
            guard reason == "stop" else {
                throw PlainError("Gemini stopped before completion. Check safety and output limits. Partial output was kept.")
            }
            events.append(.completed)
        }
        return events
    }
    public mutating func consume(line: String) throws -> [AIEvent] {
        let line = line.hasSuffix("\r") ? String(line.dropLast()) : line
        if line.isEmpty { return try flush() }
        if line.hasPrefix("data:") {
            var value = String(line.dropFirst(5)); if value.first == " " { value.removeFirst() }
            frameBytes += value.utf8.count + 1
            guard frameBytes <= 4_194_304, dataLines.count < 65536 else { throw PlainError("Provider event too large.") }
            dataLines.append(value)
        }
        return []
    }
    public mutating func flush() throws -> [AIEvent] {
        guard !dataLines.isEmpty else { return [] }
        let payload = dataLines.joined(separator: "\n"); dataLines = []; frameBytes = 0
        if payload == "[DONE]" { return [] } // Require a provider's explicit success event.
        guard let object = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else {
            throw PlainError("The AI provider returned a malformed stream.")
        }
        if provider == .gemini { return try geminiEvents(object) }
        guard let type = object["type"] as? String else { throw PlainError("The AI provider returned a malformed stream.") }
        switch type {
        case "response.output_text.delta", "response.refusal.delta": return [.text(object["delta"] as? String ?? "")]
        case "content_block_delta":
            if let delta = object["delta"] as? [String: Any], delta["type"] as? String == "text_delta" {
                return [.text(delta["text"] as? String ?? "")]
            }
            return []
        case "content_block_start":
            if let block = object["content_block"] as? [String: Any], block["type"] as? String == "text",
               let text = block["text"] as? String, !text.isEmpty { return [.text(text)] }
            return []
        case "response.completed", "message_stop": return [.completed]
        case "message_delta":
            if let delta = object["delta"] as? [String: Any], delta["stop_reason"] as? String == "max_tokens" {
                throw PlainError("The output limit was reached. Partial output was kept.")
            }
            return []
        case "error", "response.failed", "response.incomplete":
            throw PlainError("The provider could not complete this response. Check quota, model access, or output limits. Partial output was kept.")
        default: return []
        }
    }
}

/// Preserve empty lines explicitly; AsyncBytes.lines can collapse SSE frame separators.
private struct SSELines {
    private var bytes: [UInt8] = []
    private var carriageReturn = false
    mutating func consume(_ byte: UInt8) throws -> String? {
        if carriageReturn { carriageReturn = false; if byte == 10 { return nil } }
        if byte == 10 || byte == 13 {
            carriageReturn = byte == 13
            let line = try finish() ?? ""
            return line
        }
        guard bytes.count < 1_048_576 else { throw PlainError("The provider sent an oversized stream frame.") }
        bytes.append(byte); return nil
    }
    mutating func finish() throws -> String? {
        guard !bytes.isEmpty else { return nil }
        guard let string = String(bytes: bytes, encoding: .utf8) else { throw PlainError("The provider returned invalid UTF-8.") }
        bytes.removeAll(keepingCapacity: true); return string
    }
}

public enum AIClient {
    public static func stream(_ input: AIRequest, session: URLSession? = nil) -> AsyncThrowingStream<AIEvent, any Error> {
        if input.provider == .apple { return AppleAIClient.stream(input) }
        do { return try prepareCloud(input, session: session)() }
        catch { return AIStream { $0.finish(throwing:error) } }
    }
    public static func prepareCloud(_ input: AIRequest, session: URLSession? = nil) throws -> PreparedResponse {
        let request = try input.urlRequest()
        let plan = input.provider.authentication(useChatGPTPlan: input.openAIAuthentication == .chatGPTPlan) == .chatGPTPlan
        return { stream(request: request, provider: input.provider, plan: plan, session: session) }
    }
    private static func stream(request:URLRequest, provider: Provider, plan:Bool, session:URLSession?) -> AIStream {
        return AsyncThrowingStream(bufferingPolicy: .bufferingOldest(4096)) { continuation in
            @Sendable func emit(_ event: AIEvent) throws {
                guard case .enqueued = continuation.yield(event) else { throw PlainError("Provider output exceeded the editor queue. Partial output was kept.") }
            }
            let task = Task {
                do {
                    let transport = session ?? PrivateHTTP.session
                    try Task.checkCancellation()
                    let (bytes, response) = try await transport.bytes(for: request)
                    defer { bytes.task.cancel() }
                    guard let response = response as? HTTPURLResponse else { throw PlainError("Invalid provider response.") }
                    guard (200..<300).contains(response.statusCode) else {
                        if plan {
                            var diagnostic = Data()
                            for try await byte in bytes { if diagnostic.count >= 16_384 { break }; diagnostic.append(byte) }
                            throw ChatGPTAuthFailure.response(status: response.statusCode, data: diagnostic, requestID: response.value(forHTTPHeaderField: "x-request-id"))
                        }
                        throw HTTPFailure(status: response.statusCode)
                    }
                    var parser = AIEventParser(provider: provider); var lines = SSELines(); var completed = false; var total = 0
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        total += 1
                        guard total <= 32 * 1024 * 1024 else { throw PlainError("Provider stream too large. Partial output was kept.") }
                        guard let line = try lines.consume(byte) else { continue }
                        for event in try parser.consume(line: line) {
                            try emit(event)
                            if event == .completed { completed = true }
                        }
                        if completed { break }
                    }
                    if !completed {
                        if let final = try lines.finish() { for event in try parser.consume(line: final) { try emit(event); if event == .completed { completed = true } } }
                        for event in try parser.flush() { try emit(event); if event == .completed { completed = true } }
                    }
                    guard completed else { throw PlainError("The connection ended before completion. Partial output was kept.") }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

public struct HTTPFailure: LocalizedError, Sendable {
    public let status: Int
    public init(status: Int) { self.status = status }
    public var errorDescription: String? {
        switch status {
        case 401: "Authentication failed. Check the key/token in Settings."
        case 403: "Access denied. Check resource permissions, model access, or account restrictions."
        case 404: "Resource not found, or this credential cannot access it."
        case 409, 412, 422: "The remote resource changed or rejected the update. Keep your local text and import the remote version separately."
        case 413: "The request is too large. Select less text."
        case 429: "Rate limit or quota reached. Check provider usage and try again later."
        default: "The service returned HTTP \(status). Your local text was kept."
        }
    }
}
