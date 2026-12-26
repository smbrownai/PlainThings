import XCTest
@testable import PlainThingsCore

private final class StreamProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var chunks: [Data] = []
    nonisolated(unsafe) private static var status = 200
    nonisolated(unsafe) private static var count = 0
    static func configure(_ text: String, status: Int = 200) {
        lock.withLock { chunks = Data(text.utf8).map { Data([$0]) }; self.status = status; count = 0 }
    }
    static var requests: Int { lock.withLock { count } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (parts, status) = Self.lock.withLock { Self.count += 1; return (Self.chunks, Self.status) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        for part in parts { client?.urlProtocol(self, didLoad: part) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
final class StreamTransportTests: XCTestCase {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [StreamProtocol.self]
        return URLSession(configuration: configuration)
    }
    private var input: AIRequest { .init(provider: .openAI, model: "test", key: "test", messages: [.init(role: "user", text: "hi", provider: .openAI, model: "test")]) }
    func testUTF8AndFramesSplitAtEveryByte() async throws {
        StreamProtocol.configure("data: {\"type\":\"response.output_text.delta\",\"delta\":\"🌍 café\"}\r\n\r\ndata: {\"type\":\"response.completed\"}\r\n\r\n")
        let session = session(); defer { session.invalidateAndCancel() }
        var events: [AIEvent] = []
        for try await event in AIClient.stream(input, session: session) { events.append(event) }
        XCTAssertEqual(events, [.text("🌍 café"), .completed])
    }
    func testPrematureEOFIsNotSuccess() async throws {
        StreamProtocol.configure("data: {\"type\":\"response.output_text.delta\",\"delta\":\"partial\"}\n\n")
        let session = session(); defer { session.invalidateAndCancel() }
        var output = ""
        do { for try await event in AIClient.stream(input, session: session) { if case .text(let text) = event { output += text } }; XCTFail("Expected EOF error") }
        catch { XCTAssertEqual(output, "partial") }
    }
    func testQuotaFailureDoesNotAutomaticallyRetry() async throws {
        StreamProtocol.configure("quota", status: 429)
        let session = session(); defer { session.invalidateAndCancel() }
        do { for try await _ in AIClient.stream(input, session: session) { }; XCTFail("Expected quota error") }
        catch let error as HTTPFailure { XCTAssertEqual(error.status, 429) }
        XCTAssertEqual(StreamProtocol.requests, 1)
    }
}

extension StreamTransportTests {
    func testNewProviderRequestsAndHistoryIsolation() throws {
        for provider in [Provider.gemini, .grok] {
            let google = provider == .gemini
            let host = google ? "generativelanguage.googleapis.com" : "api.grok.com"
            let history = Provider.allCases.map {
                ChatMessage(role: "user", text: "only-\($0.rawValue)", provider: $0, model: "fixture")
            } + [ChatMessage(role: "assistant", text: "partial", provider: provider, model: "fixture", complete: false)]
            var input = AIRequest(provider: provider, model: provider.defaultModel, key: "fixture-secret",
                                  messages: history, workspaceID: "claude-only", maximumOutputTokens: 100)
            XCTAssertEqual(provider.authentication(useChatGPTPlan: true), .apiKey)
            let request = try input.urlRequest()
            XCTAssertEqual(request.url?.absoluteString, "https://" + host + (google ? "/v1beta/openai/chat/completions" : "/v1/responses"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-secret")
            XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-workspace-id"))
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertFalse(String(decoding: body, as: UTF8.self).contains("fixture-secret"))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["model"] as? String, provider.defaultModel)
            XCTAssertEqual(json["stream"] as? Bool, true)
            XCTAssertEqual(json[google ? "max_tokens" : "max_output_tokens"] as? Int, 100)
            if !google { XCTAssertEqual(json["store"] as? Bool, false) }
            XCTAssertEqual(json[google ? "messages" : "input"] as? [[String: String]],
                           [["role": "user", "content": "only-\(provider.rawValue)"]])
            let check = try provider.modelListRequest(key: input.key, workspace: input.workspaceID)
            XCTAssertEqual(check.url?.absoluteString, "https://" + host + (google ? "/v1beta/models" : "/v1/models"))
            XCTAssertNil(check.httpBody)
            XCTAssertEqual(check.value(forHTTPHeaderField: google ? "x-goog-api-key" : "Authorization"),
                           google ? input.key : "Bearer fixture-secret")
            input.openAIAuthentication = .chatGPTPlan
            XCTAssertThrowsError(try input.urlRequest())
            input.openAIAuthentication = .apiKey
            input.key = ""
            XCTAssertThrowsError(try input.urlRequest())
        }
    }

    func testGeminiAndGrokStreaming() async throws {
        let session = session()
        defer { session.invalidateAndCancel() }
        for provider in [Provider.gemini, .grok] {
            let frames = provider == .gemini ? [
                #"{"choices":[{"delta":{"role":"assistant"},"finish_reason":null}]}"#,
                #"{"choices":[{"delta":{"content":"Hello 🌎"},"finish_reason":null}]}"#,
                #"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#
            ] : [
                #"{"type":"response.reasoning_text.delta","delta":"not displayed"}"#,
                #"{"type":"response.output_text.delta","delta":"Hello 🌎"}"#,
                #"{"type":"response.completed","response":{"status":"completed"}}"#
            ]
            StreamProtocol.configure(frames.map { "data: \($0)\n\n" }.joined())
            let request = AIRequest(provider: provider, model: provider.defaultModel, key: "fixture",
                                    messages: [.init(role: "user", text: "hello", provider: provider, model: "fixture")])
            var events: [AIEvent] = []
            for try await event in AIClient.stream(request, session: session) { events.append(event) }
            XCTAssertEqual(events, [.text("Hello 🌎"), .completed])
        }
    }

    func testGeminiFailureIsNotCompletion() throws {
        for payload in [#"{"choices":[{"delta":{},"finish_reason":"length"}]}"#,
                        #"{"choices":[{"delta":{},"finish_reason":"content_filter"}]}"#,
                        #"{"error":{"message":"invalid"}}"#] {
            var parser = AIEventParser(provider: .gemini)
            _ = try parser.consume(line: "data: " + payload)
            XCTAssertThrowsError(try parser.flush())
        }
    }

    func testNewProviderHistoriesPersistAlongsideLegacyHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BufferStore(root: root)
        var note = NoteBuffer(text: "original")
        for provider in [Provider.claude, .gemini, .grok, .apple] {
            note.appendExchange(.init(role: "user", text: "ask", provider: provider, model: provider.defaultModel),
                                .init(role: "assistant", text: "reply", provider: provider, model: provider.defaultModel))
            note.touch()
            try await store.save(note)
        }
        let result = try await store.load()
        XCTAssertEqual(result.buffers.first?.schemaVersion, 3)
        XCTAssertEqual(result.buffers.first?.messages, note.messages)
        XCTAssertEqual(result.buffers.first?.text, "original")
    }
}
