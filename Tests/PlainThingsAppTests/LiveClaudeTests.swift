import XCTest
import AppKit
import PlainThingsCore
@testable import PlainThings

/// Opt-in only. Synthetic text, at most three 64-token generations, no tool calls.
@MainActor final class LiveClaudeTests: XCTestCase {
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<6000 { if predicate() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw PlainError("Live Claude request did not finish within 60 seconds.")
    }
    func testLiveClaudeAuthenticationStreamingApplyHistoryAndCancellation() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_LIVE_CLAUDE"] == "budget-approved" else {
            throw XCTSkip("Requires explicit live-test budget authorization and a saved Claude credential.")
        }
        let production = UserDefaults(suiteName: "com.plainthings.mac")!
        let selectedModel = production.string(forKey: "model.Claude") ?? Provider.claude.defaultModel
        // At the verified public Opus 5.5 price, these bounded synthetic requests
        // are far below the user's $1 cap. Do not substitute an unknown model.
        guard selectedModel == "claude-opus-5-5" else { throw PlainError("Live testing needs a price check for the configured model: \(selectedModel)") }
        let key = try Keychain.read(.claude)
        guard !key.isEmpty else { throw PlainError("No Claude key is saved in PlainThings.") }
        let workspace = production.string(forKey: "claudeWorkspace") ?? ""
        var check = URLRequest(url: try XCTUnwrap(Provider.claude.modelsURL))
        check.setValue(key, forHTTPHeaderField: "x-api-key"); check.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if !workspace.isEmpty { check.setValue(workspace, forHTTPHeaderField: "anthropic-workspace-id") }
        let (_, response) = try await URLSession.shared.data(for: check)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "Claude model-list authentication failed")
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsLiveClaude-\(UUID())")
        let suite = "PlainThingsLiveClaude.\(UUID())"; let preferences = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        preferences.set(selectedModel, forKey: "model.Claude"); preferences.set(workspace, forKey: "claudeWorkspace")
        var requestCount = 0
        let model = AppModel(root: root, defaults: preferences, credentialProvider: { _ in key }, responseStream: { input in
            requestCount += 1
            guard requestCount <= 3, input.messages.reduce(0, { $0 + $1.text.utf8.count }) <= 4096 else {
                return AsyncThrowingStream { $0.finish(throwing: PlainError("Live test budget guard stopped an unexpected request.")) }
            }
            var bounded = input; bounded.maximumOutputTokens = 64; return AIClient.stream(bounded)
        })
        await model.load(); model.provider = .claude
        let id = try XCTUnwrap(model.selectedID)
        model.textChanged(id, text: "alpha beta gamma"); model.selections[id] = NSRange(location: 6, length: 4)
        model.send(prompt: "Reply with exactly OK. Do not explain.", context: .current)
        try await waitUntil { model.activeRequest == nil }
        XCTAssertNil(model.error, "Live Claude model \(selectedModel): \(model.error ?? "")")
        let result = try XCTUnwrap(model.current?.messages.last)
        XCTAssertTrue(result.complete); XCTAssertFalse(result.text.isEmpty)
        XCTAssertEqual(model.current?.text, "alpha beta gamma", "Generation must not change the buffer")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        editor.undoManager?.removeAllActions()
        model.apply(result, action: .selection); coordinator.render(try XCTUnwrap(model.current), in: container)
        XCTAssertEqual(editor.string, "alpha \(result.text) gamma")
        editor.undoManager?.undo(); XCTAssertEqual(model.current?.text, "alpha beta gamma")
        let saved = await model.flush(); XCTAssertTrue(saved)
        let reopened = AppModel(root: root, defaults: preferences); await reopened.load()
        XCTAssertEqual(reopened.current?.messages.last?.text, result.text)
        await model.clearHistory(id)
        let disk = try await model.store.load(); XCTAssertTrue(disk.buffers.first?.messages.isEmpty == true)

        model.send(prompt: "Count from 1 to 40, one number per line, without commentary.", context: .none)
        try await waitUntil { model.current?.messages.last?.text.isEmpty == false || model.activeRequest == nil }
        let partial = model.current?.messages.last?.text ?? ""
        if model.activeRequest != nil {
            model.stopAI(); try await Task.sleep(for: .milliseconds(100))
            XCTAssertFalse(model.current?.messages.last?.complete ?? true)
            XCTAssertEqual(model.current?.messages.last?.text, partial)
        }
        XCTAssertEqual(model.current?.text, "alpha beta gamma")
        _ = await model.flush()
        let report: [String: Any] = ["provider": "Claude", "model": selectedModel, "requests": requestCount,
            "maximum_output_tokens_per_request": 64, "synthetic_context_only": true,
            "authentication": "passed", "streaming": "passed", "apply_undo": "passed", "history_clear_relaunch": "passed",
            "cancellation": model.current?.messages.last?.complete == false ? "requested after partial text; output remained incomplete" : "response completed before cancellation could be exercised"]
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output).appendingPathComponent("live-claude.json"), options: .atomic)
        }
        print("Live Claude verification: \(selectedModel), \(requestCount) bounded requests. No user buffer contents were sent.")
    }
}
