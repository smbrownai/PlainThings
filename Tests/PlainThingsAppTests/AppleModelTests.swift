import XCTest
import AppKit
import SwiftUI
import PlainThingsCore
@testable import PlainThings

@MainActor private final class LocalFixture {
    var keyReads = 0; var requests: [AIRequest] = []
    var continuation: AsyncThrowingStream<AIEvent, any Error>.Continuation?
    var autoFinish = true
    func stream(_ input: AIRequest) -> AsyncThrowingStream<AIEvent, any Error> {
        requests.append(input)
        let pair = AsyncThrowingStream<AIEvent, any Error>.makeStream(); continuation = pair.continuation
        if autoFinish { pair.continuation.yield(.snapshot("Par")); pair.continuation.yield(.snapshot("Result 🌍")); pair.continuation.yield(.completed); pair.continuation.finish() }
        return pair.stream
    }
}

@MainActor final class AppleModelTests: XCTestCase {
    private func fixture(_ state: LocalFixture, available: Bool = true, reject: Bool = false) async throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsAppleApp-\(UUID())")
        let suite = "PlainThingsAppleApp.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: defaults, credentialProvider: { _ in state.keyReads += 1; throw PlainError("Must not read a cloud key") }, responseStream: state.stream,
            appleStatusProvider: { .init(available: available, detail: available ? "Ready locally" : "Enable Apple Intelligence", modelName: "Fixture AFM", contextTokens: 8192) },
            appleValidator: { request in if reject { throw PlainError(AppleAIClient.contextError) }; _ = try AppleAIClient.turns(for: request) })
        await model.load(); model.provider = .apple; return (model, root)
    }
    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<1000 { if predicate() { return }; try await Task.sleep(for: .milliseconds(2)) }
        XCTFail("Timed out")
    }
    func testAPIKeyProvidersIgnoreChatGPTPlanAndKeepModelsSeparate() async throws {
        let state = LocalFixture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        defaults.set("chatGPTPlan", forKey: "openAIAuthentication")
        let model = AppModel(root: root, defaults: defaults, credentialProvider: {
            try Credential.forProvider($0).rawValue + "-fixture"
        }, responseStream: state.stream)
        await model.load()
        for provider in [Provider.gemini, .grok] {
            model.provider = provider
            defaults.set("custom-\(provider.rawValue)", forKey: "model.\(provider.rawValue)")
            model.send(prompt: "Hello", context: .none)
            try await waitFor { model.activeRequest == nil }
            XCTAssertNil(model.error)
            let request = try XCTUnwrap(state.requests.last)
            XCTAssertEqual(request.key, provider.rawValue.lowercased() + "-fixture")
            XCTAssertEqual(request.model, "custom-\(provider.rawValue)")
            XCTAssertEqual(request.openAIAuthentication, .apiKey)
            XCTAssertEqual(model.current?.messages.last?.provider, provider)
            XCTAssertTrue(model.current?.messages.last?.complete == true)
        }
        _ = await model.flush()
    }

    func testAppleChatSnapshotsApplyUndoAndHistoryPersistenceWithoutKeychain() async throws {
        _ = NSApplication.shared
        let state = LocalFixture(); let (model, root) = try await fixture(state)
        let id = try XCTUnwrap(model.selectedID); model.textChanged(id, text: "alpha beta gamma")
        model.selections[id] = .init(location: 6, length: 4)
        model.mutate(id) { $0.messages = [.init(role: "user", text: "cloud history", provider: .claude, model: "old")] }
        model.send(prompt: "rewrite", context: .current)
        try await waitFor { model.activeRequest == nil }
        XCTAssertNil(model.error); XCTAssertEqual(state.keyReads, 0); XCTAssertEqual(state.requests.count, 1)
        XCTAssertEqual(state.requests.first?.provider, .apple); XCTAssertEqual(state.requests.first?.key, "")
        XCTAssertFalse(try AppleAIClient.turns(for: XCTUnwrap(state.requests.first)).contains { $0.text.contains("cloud history") })
        let output = try XCTUnwrap(model.current?.messages.last)
        XCTAssertEqual(output.text, "Result 🌍"); XCTAssertTrue(output.complete)
        XCTAssertEqual(model.current?.text, "alpha beta gamma"); XCTAssertEqual(model.current?.schemaVersion, 2)
        let container = NSView(frame: .init(x: 0, y: 0, width: 600, height: 300)); let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        editor.undoManager?.removeAllActions()
        model.apply(output, action: .selection); coordinator.render(try XCTUnwrap(model.current), in: container)
        XCTAssertEqual(editor.string, "alpha Result 🌍 gamma")
        editor.undoManager?.undo(); XCTAssertEqual(model.current?.text, "alpha beta gamma")
        let saved = await model.flush(); XCTAssertTrue(saved, "\(model.saveErrors)")
        await model.store.closeProtectedLibrary()
        let reopenedStore = BufferStore(root: root)
        do { _ = try await reopenedStore.protectionStatus() } catch { XCTFail("Synthetic library inspection failed: \(error)") }
        let reopened = AppModel(root: root, store: reopenedStore); await reopened.load()
        XCTAssertFalse(reopened.isLocked, "\(reopened.securityStatus)")
        XCTAssertNil(reopened.error, "\(reopened.notice)")
        XCTAssertEqual(reopened.buffers.first?.messages.last?.provider, .apple)
        XCTAssertEqual(reopened.buffers.first?.messages.last?.text, "Result 🌍")
        await reopened.clearHistory(id)
        let disk = try await reopened.store.load(); XCTAssertTrue(disk.buffers.first?.messages.isEmpty == true)
    }
    func testUnavailableAndOversizePreflightKeepHistoryDraftAndProviderUnchanged() async throws {
        for (available, reject) in [(false, false), (true, true)] {
            let state = LocalFixture(); let (model, _) = try await fixture(state, available: available, reject: reject)
            model.aiPrompt = "keep this draft"; model.send(prompt: model.aiPrompt, context: .none)
            try await waitFor { model.activeRequest == nil }
            XCTAssertNotNil(model.error); XCTAssertEqual(model.aiPrompt, "keep this draft")
            XCTAssertEqual(model.provider, .apple); XCTAssertTrue(model.current?.messages.isEmpty == true)
            XCTAssertEqual(state.keyReads, 0); XCTAssertTrue(state.requests.isEmpty)
            _ = await model.flush()
        }
    }
    func testEveryTransformationUsesCapturedSelectionWithAppleAndNoCloudKey() async throws {
        let state = LocalFixture(); let (model, _) = try await fixture(state)
        let id = try XCTUnwrap(model.selectedID); model.textChanged(id, text: "alpha beta gamma")
        model.selections[id] = .init(location: 6, length: 4)
        for command in ["Rewrite", "Summarize", "Explain", "My custom instruction"] {
            model.send(prompt: command, context: .current, transform: true)
            try await waitFor { model.activeRequest == nil }; XCTAssertNil(model.error)
            let prompt = try XCTUnwrap(state.requests.last?.messages.last?.text)
            XCTAssertTrue(prompt.contains("<buffer-text>\nbeta\n</buffer-text>")); XCTAssertFalse(prompt.contains("alpha beta gamma"))
            XCTAssertEqual(model.current?.text, "alpha beta gamma")
        }
        XCTAssertEqual(state.requests.count, 4); XCTAssertEqual(state.keyReads, 0)
        _ = await model.flush()
    }
    func testStopAndClearRejectLateAppleSnapshots() async throws {
        let state = LocalFixture(); state.autoFinish = false
        let (model, _) = try await fixture(state)
        model.send(prompt: "chat", context: .none)
        try await waitFor { state.continuation != nil }
        state.continuation?.yield(.snapshot("partial"))
        try await waitFor { model.current?.messages.last?.text == "partial" }
        model.provider = .claude; XCTAssertEqual(model.requestProvider, .apple)
        model.stopAI(); state.continuation?.yield(.snapshot("late"))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(model.current?.messages.last?.text, "partial"); XCTAssertFalse(model.current?.messages.last?.complete ?? true)
        await model.clearHistory(try XCTUnwrap(model.selectedID))
        state.continuation?.yield(.snapshot("late after clear")); state.continuation?.finish()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(model.current?.messages.isEmpty == true); XCTAssertNil(model.activeRequest); XCTAssertEqual(state.keyReads, 0)
        let disk = try await model.store.load(); XCTAssertTrue(disk.buffers.first?.messages.isEmpty == true)
    }
    func testStopBeforeApplePreflightFinishesDoesNotPersistOrStartGeneration() async throws {
        let state = LocalFixture(); let (model, _) = try await fixture(state)
        model.aiPrompt = "draft"; model.send(prompt: model.aiPrompt, context: .none); model.stopAI()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertTrue(model.current?.messages.isEmpty == true); XCTAssertTrue(state.requests.isEmpty)
        XCTAssertEqual(model.aiPrompt, "draft"); XCTAssertEqual(state.keyReads, 0)
        _ = await model.flush()
    }
    func testApplePanelLayoutsReadyAndScrollableUnavailable() async throws {
        for (available, size, scheme, name) in [
            (true, NSSize(width: 345, height: 720), ColorScheme.dark, "apple-panel-ready"),
            (false, NSSize(width: 345, height: 450), ColorScheme.light, "apple-panel-small-unavailable")
        ] {
            let state = LocalFixture(); let (model, _) = try await fixture(state, available: available)
            model.refreshAppleStatus()
            let host = NSHostingView(rootView: AIPanel(model: model).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            host.frame = .init(origin: .zero, size: size); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(host.bounds.size, size); XCTAssertEqual(state.keyReads, 0)
            if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"], let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
            _ = await model.flush()
        }
    }
    func testAppleNeverMapsToSavedCloudCredential() {
        XCTAssertThrowsError(try Credential.forProvider(.apple))
        XCTAssertEqual(try Credential.forProvider(.openAI), .openAI)
        XCTAssertEqual(try Credential.forProvider(.claude), .claude)
    }
}
