import XCTest
@testable import PlainThingsCore

final class AppleProviderTests: XCTestCase {
    func testProvidersAndNoAppleNetworkEndpoint() {
        XCTAssertEqual(Provider.allCases.map(\.rawValue), ["ChatGPT", "Claude", "Gemini", "Grok", "Apple"])
        XCTAssertNil(Provider.apple.modelsURL)
        XCTAssertEqual(Provider.openAI.modelsURL?.host, "api.openai.com")
        XCTAssertEqual(Provider.claude.modelsURL?.host, "api.anthropic.com")
        let request = AIRequest(provider: .apple, model: "arbitrary model ignored", key: "must-never-leave", messages: [])
        XCTAssertThrowsError(try request.urlRequest()) { XCTAssertTrue($0.localizedDescription.contains("HTTP")) }
    }
    func testLocalTurnsFilterProvidersIncompleteOutputAndPreservePendingMessages() throws {
        let input = AIRequest(provider: .apple, model: "local", key: "", messages: [
            .init(role: "user", text: "cloud-only", provider: .claude, model: "cloud"),
            .init(role: "user", text: "first", provider: .apple, model: "local"),
            .init(role: "assistant", text: "partial", provider: .apple, model: "local", complete: false),
            .init(role: "user", text: "second 🌍", provider: .apple, model: "local"),
            .init(role: "assistant", text: "answer", provider: .apple, model: "local"),
            .init(role: "user", text: "third", provider: .apple, model: "local")])
        let turns = try AppleAIClient.turns(for: input)
        XCTAssertEqual(turns.map(\.role), ["user", "assistant", "user"])
        XCTAssertEqual(turns.map(\.text), ["first\n\nsecond 🌍", "answer", "third"])
    }
    func testCloudPayloadNeverForwardsAppleHistory() throws {
        let messages: [ChatMessage] = [
            .init(role: "user", text: "LOCAL_PRIVATE_MARKER", provider: .apple, model: "local"),
            .init(role: "user", text: "OPENAI_MARKER", provider: .openAI, model: "cloud"),
            .init(role: "user", text: "CLAUDE_MARKER", provider: .claude, model: "cloud")]
        for provider in [Provider.openAI, .claude] {
            let body = try XCTUnwrap(AIRequest(provider: provider, model: "fixture", key: "fake", messages: messages).urlRequest().httpBody)
            let wire = String(decoding: body, as: UTF8.self)
            XCTAssertFalse(wire.contains("LOCAL_PRIVATE_MARKER"))
            XCTAssertTrue(wire.contains(provider == .openAI ? "OPENAI_MARKER" : "CLAUDE_MARKER"))
            XCTAssertFalse(wire.contains(provider == .openAI ? "CLAUDE_MARKER" : "OPENAI_MARKER"))
        }
    }
    func testLocalBudgetsAndMalformedOrOversizedInputFailClosed() throws {
        XCTAssertEqual(try AppleAIClient.responseBudget(contextSize: 4096, requested: 8192), 1024)
        XCTAssertEqual(try AppleAIClient.responseBudget(contextSize: 8192, requested: 8192), 2048)
        XCTAssertEqual(try AppleAIClient.responseBudget(contextSize: 8192, requested: 64), 64)
        XCTAssertThrowsError(try AppleAIClient.responseBudget(contextSize: 0, requested: 64))
        XCTAssertThrowsError(try AppleAIClient.responseBudget(contextSize: 8192, requested: 0))
        for messages in [[], [.init(role: "assistant", text: "no prompt", provider: .apple, model: "local")], [.init(role: "system", text: "untrusted instructions", provider: .apple, model: "local")]] as [[ChatMessage]] {
            XCTAssertThrowsError(try AppleAIClient.turns(for: .init(provider: .apple, model: "local", key: "", messages: messages)))
        }
        let huge = ChatMessage(role: "user", text: String(repeating: "x", count: 1_000_001), provider: .apple, model: "local")
        XCTAssertThrowsError(try AppleAIClient.turns(for: .init(provider: .apple, model: "local", key: "", messages: [huge])))
    }
    func testAppleDispatcherCannotCreateCloudRequestForInvalidInput() async {
        let input = AIRequest(provider: .apple, model: "cloud-model", key: "unexpected-key", messages: [])
        do {
            for try await _ in AIClient.stream(input) { XCTFail("An invalid local input must not generate") }
            XCTFail("Expected local validation failure")
        } catch { XCTAssertTrue(error.localizedDescription.contains("user prompt")) }
    }
    func testLocalAdapterRejectsCloudProviderWithoutTryingAnotherProvider() async {
        do {
            for try await _ in AppleAIClient.stream(.init(provider: .claude, model: "cloud", key: "", messages: [])) { XCTFail("Unexpected output") }
            XCTFail("Expected provider mismatch")
        } catch { XCTAssertTrue(error.localizedDescription.contains("only Apple")) }
    }
}

@MainActor final class AppleHistoryStorageTests: XCTestCase {
    func testVersionTwoHistoryCoexistsWithLegacyNotesAndClearsRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsAppleStorage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BufferStore(root: root)
        let legacy = NoteBuffer(title: "Legacy", text: "legacy preserved")
        try await store.save(legacy)
        var apple = NoteBuffer(title: "Apple", text: "buffer preserved"); apple.schemaVersion = 2
        apple.messages = [.init(role: "user", text: "local-history-marker", provider: .apple, model: "AFM")]
        try await store.save(apple); apple.touch(); try await store.save(apple)
        let loaded = try await store.load(); XCTAssertEqual(loaded.buffers.count, 2)
        XCTAssertEqual(loaded.buffers.first { $0.id == legacy.id }?.schemaVersion, 1)
        XCTAssertEqual(loaded.buffers.first { $0.id == apple.id }?.messages.first?.provider, .apple)
        apple.messages = []; apple.touch(); try await store.clearHistory(apple)
        let cleared = try await store.load(); XCTAssertTrue(cleared.buffers.first { $0.id == apple.id }?.messages.isEmpty == true)
        for file in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Buffers"), includingPropertiesForKeys: nil) {
            XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("local-history-marker"))
        }
        var future = apple; future.schemaVersion = 9; future.touch()
        let path = root.appendingPathComponent("Buffers/\(apple.id).json")
        let bytes = try JSONEncoder().encode(future); try bytes.write(to: path)
        let protected = try await store.load(); XCTAssertEqual(protected.buffers.count, 1)
        XCTAssertEqual(try Data(contentsOf: path), bytes)
    }
}
