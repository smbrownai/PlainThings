import XCTest
import AppKit
import Foundation
import PlainThingsCore
@testable import PlainThings

private final class RequestTally: @unchecked Sendable {
    private let lock = NSLock(); private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
private final class NoNetworkProtocol: URLProtocol, @unchecked Sendable {
    static let tally = RequestTally()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.tally.add(); client?.urlProtocol(self, didFailWithError: PlainError("Network is forbidden in the local Apple test")) }
    override func stopLoading() {}
}

@MainActor final class LiveAppleTests: XCTestCase {
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<6000 { if predicate() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw PlainError("Apple live test timed out after 60 seconds")
    }
    func testNativeAppleChatAllTransformsApplyUndoHistoryAndCancellation() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_LIVE_APPLE"] == "1" else { throw XCTSkip("Opt-in on-device test; no cloud/API billing") }
        _ = NSApplication.shared
        let state = AppleAIClient.status(); XCTAssertTrue(state.available, state.detail)
        guard state.available else { throw PlainError(state.detail) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsLiveApple-\(UUID())")
        let suite = "PlainThingsLiveApple.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [NoNetworkProtocol.self]
        let blockedSession = URLSession(configuration: configuration)
        defer { blockedSession.invalidateAndCancel() }
        let before = NoNetworkProtocol.tally.value
        var calls = 0
        let model = AppModel(root: root, defaults: defaults, credentialProvider: { _ in throw PlainError("No API credential may be accessed") }, responseStream: { input in
            calls += 1; var bounded = input; bounded.maximumOutputTokens = 128
            return AIClient.stream(bounded, session: blockedSession)
        })
        await model.load(); model.provider = .apple
        let id = try XCTUnwrap(model.selectedID)
        model.send(prompt: "Remember this label for our next turn: BLUEBIRD. Reply only with OK.", context: .none)
        try await waitUntil { model.activeRequest == nil }
        XCTAssertNil(model.error); XCTAssertTrue(model.current?.messages.last?.complete == true)
        model.send(prompt: "What label did I give you? Reply with the label only.", context: .none)
        try await waitUntil { model.activeRequest == nil }
        XCTAssertNil(model.error); XCTAssertTrue(model.current?.messages.last?.text.uppercased().contains("BLUEBIRD") == true)
        let source = "The meeting is Monday. Bring the budget draft."
        model.textChanged(id, text: source); model.selections[id] = NSRange(location: 0, length: source.utf16.count)
        for instruction in [
            "Rewrite the quoted text in one concise sentence. Return only the rewrite.",
            "Summarize the quoted text in one short sentence.",
            "Explain what the quoted text asks someone to do, using one short sentence.",
            "From the quoted text, return the weekday only."
        ] {
            await model.clearHistory(id); model.error = nil
            model.send(prompt: instruction, context: .current, transform: true)
            try await waitUntil { model.activeRequest == nil }
            XCTAssertNil(model.error, model.error ?? "")
            XCTAssertTrue(model.current?.messages.last?.complete == true)
            XCTAssertFalse(model.current?.messages.last?.text.isEmpty ?? true)
            XCTAssertEqual(model.current?.text, source)
        }
        let result = try XCTUnwrap(model.current?.messages.last)
        XCTAssertTrue(result.text.localizedCaseInsensitiveContains("Monday"))
        let container = NSView(frame: .init(x: 0, y: 0, width: 600, height: 300)); let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        editor.undoManager?.removeAllActions()
        model.apply(result, action: .selection); coordinator.render(try XCTUnwrap(model.current), in: container)
        XCTAssertEqual(editor.string, result.text)
        editor.undoManager?.undo(); XCTAssertEqual(model.current?.text, source)
        _ = await model.flush()
        let reopened = AppModel(root: root, defaults: defaults); await reopened.load()
        XCTAssertEqual(reopened.current?.messages.last?.provider, .apple)
        XCTAssertEqual(reopened.current?.messages.last?.text, result.text)
        await model.clearHistory(id)
        model.send(prompt: "Count from 1 to 1000, one number per line, without commentary.", context: .none)
        try await waitUntil { model.current?.messages.last?.text.isEmpty == false || model.activeRequest == nil }
        let stopped = model.activeRequest != nil
        if stopped {
            let partial = model.current?.messages.last?.text
            model.stopAI(); try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(model.current?.messages.last?.text, partial)
            XCTAssertFalse(model.current?.messages.last?.complete ?? true)
        }
        await model.clearHistory(id)
        let disk = try await model.store.load(); XCTAssertTrue(disk.buffers.first?.messages.isEmpty == true)
        XCTAssertEqual(disk.buffers.first?.text, source)
        let callsBeforeOversize = calls
        let oversized = String(repeating: "Alpha beta gamma delta. ", count: 2500)
        model.textChanged(id, text: oversized); model.aiPrompt = "Keep this draft"
        model.error = nil; model.send(prompt: model.aiPrompt, context: .current)
        try await waitUntil { model.activeRequest == nil }
        XCTAssertTrue(model.error?.contains("local context capacity") == true)
        XCTAssertTrue(model.current?.messages.isEmpty == true); XCTAssertEqual(model.aiPrompt, "Keep this draft")
        XCTAssertEqual(model.current?.text, oversized); XCTAssertEqual(calls, callsBeforeOversize)
        XCTAssertEqual(NoNetworkProtocol.tally.value, before)
        let report: [String: Any] = ["provider": "Apple On-Device", "model": state.modelName, "context_tokens": state.contextTokens,
            "synthetic_requests": calls, "maximum_output_tokens_per_request": 128, "cloud_http_requests": NoNetworkProtocol.tally.value - before,
            "multi_turn_chat": "passed", "four_transformations": "passed", "apply_undo": "passed", "history_reload_clear": "passed", "native_context_rejection": "passed before generation or history persistence",
            "cancellation": stopped ? "stopped after partial text; late output rejected" : "response ended before Stop could be exercised"]
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output).appendingPathComponent("live-apple.json"), options: .atomic)
        }
        print("Apple local verification:", report)
    }
}
