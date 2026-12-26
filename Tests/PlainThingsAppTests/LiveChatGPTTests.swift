import XCTest
import AppKit
import PlainThingsCore
@testable import PlainThings

/// Explicit opt-in after the user signs in. Never reads or transmits real notes.
@MainActor final class LiveChatGPTTests: XCTestCase {
    func testLivePlanChatTransformationApplyUndoHistoryAndStop() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_LIVE_CHATGPT"] == "user-approved" else {
            throw XCTSkip("Requires user-completed browser sign-in and approval for three small synthetic ChatGPT-plan requests.")
        }
        let production = UserDefaults(suiteName: "com.plainthings.mac")!
        let session = ChatGPTSession(defaults: production); session.load()
        guard session.selected?.canUsePlan == true, session.selected?.accessToken.isEmpty == false else { throw PlainError("Complete Continue with ChatGPT in the signed app before the live test.") }
        await session.refreshModels()
        guard !session.models.isEmpty, session.models.contains(where: { $0.slug == session.model }) else { throw PlainError("No verified account model is available. Check Connections status.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsLiveChatGPT-\(UUID())")
        let name = "PlainThingsLiveChatGPT.\(UUID())"; let preferences = UserDefaults(suiteName: name)!
        preferences.set(OpenAIAuthentication.chatGPTPlan.rawValue, forKey: "openAIAuthentication")
        defer { try? FileManager.default.removeItem(at: root); preferences.removePersistentDomain(forName: name) }
        var count = 0
        let model = AppModel(root: root, defaults: preferences, credentialProvider: { _ in throw PlainError("Live plan test must never read an API key.") }, responseStream: { input in
            count += 1
            guard count <= 3, input.openAIAuthentication == .chatGPTPlan, input.messages.reduce(0, { $0 + $1.text.utf8.count }) <= 4096 else {
                return AsyncThrowingStream { $0.finish(throwing: PlainError("Live test exceeded its synthetic-request guard.")) }
            }
            return AIClient.stream(input)
        }, chatGPT: session)
        defer { model.stopAI() }
        func wait(_ predicate: () -> Bool) async throws {
            for _ in 0..<6000 { if predicate() { return }; try await Task.sleep(for: .milliseconds(10)) }
            model.stopAI(); throw PlainError("Live ChatGPT request exceeded the 60-second client timeout.")
        }
        await model.load(); let id = try XCTUnwrap(model.selectedID)
        model.textChanged(id, text: "alpha beta gamma"); model.selections[id] = NSRange(location: 6, length: 4)
        model.send(prompt: "Reply with exactly OK. No explanation.", context: .none)
        try await wait { model.activeRequest == nil }
        guard model.error == nil, model.current?.messages.last?.complete == true,
              model.current?.messages.last?.text.isEmpty == false else {
            throw PlainError(model.error ?? "Live ChatGPT chat did not complete with text.")
        }
        XCTAssertEqual(model.current?.messages.last?.text.trimmingCharacters(in: .whitespacesAndNewlines), "OK")
        model.send(prompt: "Return the quoted word in uppercase only. No explanation.", context: .selection, transform: true)
        try await wait { model.activeRequest == nil }
        guard model.error == nil else { throw PlainError(model.error ?? "Live ChatGPT transformation failed.") }
        let transformed = try XCTUnwrap(model.current?.messages.last)
        guard transformed.complete, !transformed.text.isEmpty else { throw PlainError("Live ChatGPT transformation did not complete with text.") }
        XCTAssertEqual(transformed.text.trimmingCharacters(in: .whitespacesAndNewlines), "BETA")
        XCTAssertEqual(model.current?.text, "alpha beta gamma")
        let container = NSView(frame: .init(x: 0, y: 0, width: 600, height: 400)); let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        editor.undoManager?.removeAllActions(); model.apply(transformed, action: .selection)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        XCTAssertEqual(editor.string, "alpha \(transformed.text) gamma")
        editor.undoManager?.undo(); XCTAssertEqual(model.current?.text, "alpha beta gamma")
        let saved = await model.flush(); XCTAssertTrue(saved)
        let reload = AppModel(root: root, defaults: preferences, chatGPT: session); await reload.load()
        XCTAssertEqual(reload.current?.messages.count, 4)
        await model.clearHistory(id); let cleared = try await model.store.load()
        XCTAssertTrue(cleared.buffers.first?.messages.isEmpty == true)
        model.send(prompt: "Count from 1 to 100, one number per line. No explanation.", context: .none)
        try await wait { model.current?.messages.last?.text.isEmpty == false || model.activeRequest == nil }
        guard model.error == nil, model.current?.messages.last?.text.isEmpty == false else {
            throw PlainError(model.error ?? "Live ChatGPT Stop check did not receive any text.")
        }
        let wasStreaming = model.activeRequest != nil
        model.stopAI(); let partial = model.current?.messages.last?.text
        try await Task.sleep(for: .milliseconds(150)); XCTAssertEqual(model.current?.messages.last?.text, partial)
        if wasStreaming { XCTAssertFalse(model.current?.messages.last?.complete ?? true) }
        _ = await model.flush()
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            let report: [String: Any] = ["provider": "ChatGPT plan", "model": session.model, "requests": count,
                "synthetic_context_only": true, "api_key_reads": 0, "model_catalog": "passed", "chat_streaming": "passed",
                "transformation_review_apply_undo": "passed", "history_reload_clear": "passed",
                "stop": wasStreaming ? "cancelled after first partial text; late deltas suppressed" : "response completed before cancellation"]
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output).appendingPathComponent("live-chatgpt.json"), options: .atomic)
        }
    }
}
