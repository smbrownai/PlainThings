import XCTest
import AppKit
import SwiftUI
import PlainThingsCore
@testable import PlainThings

private final class OneShotWriteFault: @unchecked Sendable {
    private let lock = NSLock(); private var stage: BufferWriteStage?
    func arm(_ stage: BufferWriteStage) { lock.withLock { self.stage = stage } }
    func check(_ candidate: BufferWriteStage) throws {
        let fail = lock.withLock { if stage == candidate { stage = nil; return true }; return false }
        if fail { throw PlainError("Injected interrupted write") }
    }
}

@MainActor private final class ControlledAI {
    var requests: [AIRequest] = []
    var continuation: AsyncThrowingStream<AIEvent, any Error>.Continuation?
    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, any Error> {
        requests.append(request)
        let pair = AsyncThrowingStream<AIEvent, any Error>.makeStream(); continuation = pair.continuation; return pair.stream
    }
    func finish(_ text: String) { continuation?.yield(.text(text)); continuation?.yield(.completed); continuation?.finish() }
}

@MainActor final class AuditAppTests: XCTestCase {
    func testVerifiedConnectionSurvivesLegacyCleanupFailure() throws {
        var verified = false
        let cleaned = try Keychain.saveConnection(verifySave: { verified = true }, deleteLegacy: {
            XCTAssertTrue(verified)
            throw PlainError("Denied")
        })
        XCTAssertTrue(verified)
        XCTAssertFalse(cleaned)
        XCTAssertTrue(try Keychain.saveConnection(verifySave: {}, deleteLegacy: {}))
        XCTAssertThrowsError(try Keychain.saveConnection(verifySave: { throw PlainError("Verification failed") },
            deleteLegacy: { XCTFail("Original must be kept") }))
    }

    func testRecoveryCopyOnlyConfirmsSuccess() {
        XCTAssertTrue(EncryptionRecoverySetupView.copyStatus(false).contains("Could not copy"))
        XCTAssertTrue(EncryptionRecoverySetupView.copyStatus(true).contains("60 seconds"))
    }

    private func fixture(ai: ControlledAI? = nil, fault: OneShotWriteFault? = nil, credentialProvider: @escaping (Provider) throws -> String = { _ in "fixture-only" }) throws -> (AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsAudit-\(UUID())")
        let suite = "PlainThingsAudit.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = BufferStore(root: root, failureInjector: { stage, _ in try fault?.check(stage) })
        let model = AppModel(root: root, defaults: defaults, credentialProvider: credentialProvider, responseStream: { request in
            ai?.stream(request) ?? AsyncThrowingStream { $0.finish() }
        }, store: store)
        return (model, root)
    }
    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<500 { if predicate() { return }; try await Task.sleep(for: .milliseconds(2)) }
        XCTFail("Timed out waiting for model state")
    }
    func testClaudeRequestUsesCurrentKeyWhenLegacyCleanupIsDenied() async throws {
        let ai = ControlledAI()
        var cleanups = 0
        let (model, _) = try fixture(ai: ai, credentialProvider: { provider in
            let credential = try Credential.forProvider(provider)
            XCTAssertEqual(credential, .claude)
            return try Keychain.readProtected(account: credential.rawValue, fetch: { legacy in
                XCTAssertFalse(legacy)
                return "synthetic-current-key"
            }, addCurrent: { _ in XCTFail("Current key already exists") }, deleteLegacy: {
                cleanups += 1
                throw NSError(domain: NSOSStatusErrorDomain, code: -25244)
            })
        })
        await model.load()
        model.provider = .claude
        model.send(prompt: "Hello", context: .none)
        XCTAssertNil(model.error)
        try await waitFor { !ai.requests.isEmpty }
        XCTAssertEqual(ai.requests.first?.key, "synthetic-current-key")
        XCTAssertEqual(cleanups, 1)
        ai.finish("Done")
        try await waitFor { model.activeRequest == nil }
        _ = await model.flush()
    }

    func testLegacyCleanupRequiresVerifiedMigration() throws {
        var current = "", cleanups = 0
        func migrate(verify: Bool) throws -> String {
            try Keychain.readProtected(account: Credential.claude.rawValue, fetch: { legacy in
                legacy ? "synthetic-old-key" : current
            }, addCurrent: { data in
                current = verify ? String(decoding: data, as: UTF8.self) : ""
            }, deleteLegacy: {
                cleanups += 1
                throw NSError(domain: NSOSStatusErrorDomain, code: -25244)
            })
        }
        XCTAssertThrowsError(try migrate(verify: false))
        XCTAssertEqual(cleanups, 0)
        XCTAssertEqual(try migrate(verify: true), "synthetic-old-key")
        XCTAssertEqual(cleanups, 1)
    }

    func testUnpinLastBufferAndRemountKeepsUndoSelectionAndScroll() async throws {
        let (model, _) = try fixture(); await model.load(); let note = try XCTUnwrap(model.current)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        let scroll = model.editorSessions.scrollView(for: note); scroll.frame = container.bounds; container.addSubview(scroll)
        let text = try XCTUnwrap(scroll.documentView as? PlainTextView)
        text.frame = NSRect(x: 0, y: 0, width: 600, height: 6000); text.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        let first = NativeEditor.Coordinator(model: model); first.displayedID = note.id
        first.identities[ObjectIdentifier(text)] = note.id; text.delegate = first
        text.insertText("Original", replacementRange: NSRange(location: 0, length: 0))
        text.undoManager?.removeAllActions()
        text.breakUndoCoalescing(); text.insertText(" changed", replacementRange: text.selectedRange()); text.breakUndoCoalescing()
        text.setSelectedRange(NSRange(location: 2, length: 3))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 400)); let before = scroll.contentView.bounds.origin
        model.unpin(note.id); XCTAssertEqual(model.current?.id, note.id); XCTAssertTrue(model.pinnedIDs.isEmpty)
        NativeEditor.dismantleNSView(container, coordinator: first)
        model.select(note.id); XCTAssertTrue(model.pinnedIDs.isEmpty)
        let remounted = model.editorSessions.scrollView(for: try XCTUnwrap(model.current))
        XCTAssertTrue(remounted === scroll)
        let second = NativeEditor.Coordinator(model: model); second.identities[ObjectIdentifier(text)] = note.id; text.delegate = second
        container.addSubview(remounted); model.editorSessions.restore(note.id)
        XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 3)); XCTAssertEqual(scroll.contentView.bounds.origin, before)
        XCTAssertTrue(text.undoManager?.canUndo == true); text.undoManager?.undo()
        XCTAssertEqual(text.string, "Original"); XCTAssertEqual(model.current?.text, "Original")
        _ = await model.flush()
    }
    func testCurrentBlockContextQuotesOnlyTheBlockAtTheSelectionStart() async throws {
        let ai = ControlledAI()
        let (model, _) = try fixture(ai: ai)
        await model.load()
        let id = try XCTUnwrap(model.selectedID)
        let text = "private 🌍\nline one\nline two\nother"
        let selected = (text as NSString).range(of: "line one\nline two")
        model.textChanged(id, text: text, blockBreaks: [selected.location - 1, NSMaxRange(selected)])
        model.selections[id] = NSRange(location: selected.location + 1, length: selected.length + 2)
        model.send(prompt: "Review", context: .block)
        try await waitFor { !ai.requests.isEmpty }
        let message = try XCTUnwrap(ai.requests.first?.messages.last?.text)
        XCTAssertTrue(message.hasSuffix("<buffer-text>\nline one\nline two\n</buffer-text>"))
        XCTAssertFalse(message.contains("private"))
        XCTAssertFalse(message.contains("other"))
        ai.finish("Done")
        try await waitFor { model.activeRequest == nil }
        _ = await model.flush()
    }

    func testFullBufferContextStillOffersIndependentInsertReplaceAndAppend() async throws {
        let cases: [(AppModel.ApplyAction, String)] = [
            (.insert, "alpha Xbeta gamma"), (.selection, "alpha X gamma"), (.buffer, "X"),
            (.append, "alpha beta gamma\nX"), (.newBlock, "alpha beta gamma\nX"), (.newBuffer, "X")
        ]
        XCTAssertEqual(AppModel.ApplyAction.allCases.map(\.rawValue), [
            "Insert at Captured Cursor", "Replace Captured Selection", "Replace Entire Buffer",
            "Append to Buffer", "Add as New Block", "Create New Buffer"
        ])
        for (action, expected) in cases {
            let ai = ControlledAI(); let (model, _) = try fixture(ai: ai); await model.load()
            let id = try XCTUnwrap(model.selectedID); model.textChanged(id, text: "alpha beta gamma")
            model.selections[id] = NSRange(location: 6, length: 4)
            model.send(prompt: "Return X", context: .current)
            try await waitFor { !ai.requests.isEmpty }
            XCTAssertTrue(ai.requests[0].messages.last?.text.contains("alpha beta gamma") == true)
            ai.finish("X"); try await waitFor { model.activeRequest == nil }
            let result = try XCTUnwrap(model.current?.messages.last)
            XCTAssertEqual(result.editTargets?.insertion.location, 6); XCTAssertEqual(result.editTargets?.selection?.length, 4)
            model.apply(result, action: action); XCTAssertEqual(model.current?.text, expected)
            XCTAssertEqual(model.current?.blockBreaks, action == .newBlock ? [16] : nil)
            XCTAssertFalse(model.hasSelection)
            if action == .newBuffer {
                XCTAssertNotEqual(model.selectedID, id)
                XCTAssertEqual(model.buffers.first { $0.id == id }?.text, "alpha beta gamma")
            }
            if action == .newBlock {
                let coordinator = NativeEditor.Coordinator(model: model)
                let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
                coordinator.render(try XCTUnwrap(model.current), in: container)
                let view = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
                view.undoManager?.undo()
                XCTAssertEqual(model.current?.text, "alpha beta gamma")
                XCTAssertNil(model.current?.blockBreaks)
                view.undoManager?.redo()
                XCTAssertEqual(model.current?.text, expected)
                XCTAssertEqual(model.current?.blockBreaks, [16])
            }
            _ = await model.flush()
        }
    }
    func testSelectionContextIsInvalidAfterSwitchingToUnselectedBuffer() async throws {
        let (model, _) = try fixture(); await model.load(); let id = try XCTUnwrap(model.selectedID)
        model.textChanged(id, text: "selected"); model.selections[id] = NSRange(location: 0, length: 4)
        XCTAssertTrue(model.hasSelection)
        model.create(title: "No selection"); XCTAssertFalse(model.hasSelection)
        model.send(prompt: "Do not send", context: .selection); XCTAssertNotNil(model.error); XCTAssertNil(model.activeRequest)
        _ = await model.flush()
    }
    func testClearDuringStreamRejectsLateEventsAndRemovesPersistedHistory() async throws {
        let ai = ControlledAI(); let (model, _) = try fixture(ai: ai); await model.load()
        let id = try XCTUnwrap(model.selectedID)
        model.send(prompt: "Start", context: .none); try await waitFor { !ai.requests.isEmpty }
        ai.continuation?.yield(.text("partial")); try await waitFor { model.current?.messages.last?.text == "partial" }
        await model.clearHistory(id); ai.finish("late result"); try await Task.sleep(for: .milliseconds(20))
        XCTAssertNil(model.activeRequest); XCTAssertTrue(model.current?.messages.isEmpty == true)
        let disk = try await model.store.load(); XCTAssertTrue(disk.buffers.first?.messages.isEmpty == true)
    }
    func testProviderErrorsAndStopPreserveBufferAndPartialOutput() async throws {
        let ai = ControlledAI(); let (model, _) = try fixture(ai: ai); await model.load()
        let id = try XCTUnwrap(model.selectedID); model.textChanged(id, text: "local work")
        for status in [401, 403, 413, 429, 500] {
            model.error = nil; let count = ai.requests.count
            model.send(prompt: "Start", context: .none); try await waitFor { ai.requests.count > count }
            ai.continuation?.yield(.text("partial")); ai.continuation?.finish(throwing: HTTPFailure(status: status))
            try await waitFor { model.activeRequest == nil }
            XCTAssertNotNil(model.error); XCTAssertEqual(model.current?.text, "local work"); XCTAssertFalse(model.current?.messages.last?.complete ?? true)
        }
        let count = ai.requests.count; model.send(prompt: "Stop me", context: .none); try await waitFor { ai.requests.count > count }
        model.stopAI(); ai.finish("late"); try await Task.sleep(for: .milliseconds(10))
        XCTAssertNotEqual(model.current?.messages.last?.text, "late"); XCTAssertEqual(model.current?.text, "local work")
        _ = await model.flush()
    }
    func testFailedHistoryCleanupRetriesFullOperation() async throws {
        let fault = OneShotWriteFault(); let (model, root) = try fixture(fault: fault); await model.load()
        let id = try XCTUnwrap(model.selectedID)
        model.mutate(id) { $0.messages = [.init(role: "user", text: "old transcript", provider: .claude, model: "test")] }
        _ = await model.flush()
        let recovery = root.appendingPathComponent("Recovery/\(id.uuidString)-example.damaged")
        try Data("old transcript".utf8).write(to: recovery)
        fault.arm(.clearHistoryCopies); await model.clearHistory(id)
        XCTAssertTrue(model.dirty.contains(id)); XCTAssertNotNil(model.saveErrors[id]); XCTAssertTrue(FileManager.default.fileExists(atPath: recovery.path))
        await model.save(id); XCTAssertFalse(model.dirty.contains(id)); XCTAssertNil(model.saveErrors[id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovery.path))
        let previous = root.appendingPathComponent("Buffers/\(id.uuidString).json.previous")
        XCTAssertFalse(try String(contentsOf: previous, encoding: .utf8).contains("old transcript"))
    }
    func testSaveFailureBlocksFlushAndRemoteSuccessDoesNotReportLocalLinkSaved() async throws {
        let fault = OneShotWriteFault(); let (model, _) = try fixture(fault: fault); await model.load(); _ = await model.flush()
        let note = try XCTUnwrap(model.current); model.textChanged(note.id, text: "unsaved local work")
        fault.arm(.currentCopy); let flushed = await model.flush(); XCTAssertFalse(flushed)
        XCTAssertTrue(model.dirty.contains(note.id)); XCTAssertEqual(model.current?.text, "unsaved local work")
        fault.arm(.currentCopy)
        await model.linked(.init(kind: .gist, path: "test.txt", gistID: "abc", version: "remote"), to: try XCTUnwrap(model.current))
        XCTAssertTrue(model.error?.contains("GitHub saved") == true); XCTAssertTrue(model.dirty.contains(note.id))
        let retry = await model.flush(); XCTAssertTrue(retry)
    }
    func testAtomicDeleteAndRestoreSurviveCleanupInterruption() async throws {
        let fault = OneShotWriteFault(); let (model, root) = try fixture(fault: fault); await model.load(); _ = await model.flush()
        let note = try XCTUnwrap(model.current)
        fault.arm(.deletionCleanup); let warnings = try await model.store.delete(note); XCTAssertEqual(warnings.count, 1)
        let afterDelete = try await BufferStore(root: root).load(); XCTAssertTrue(afterDelete.buffers.isEmpty)
        let deleted = try await model.store.deleted(); fault.arm(.restorationCleanup)
        let restored = try await model.store.restore(try XCTUnwrap(deleted.first)); XCTAssertEqual(restored.notices.count, 1)
        let afterRestore = try await BufferStore(root: root).load(); XCTAssertEqual(afterRestore.buffers.first?.id, note.id)
        let trash = try await model.store.deleted(); XCTAssertTrue(trash.isEmpty)
    }
    func testRelaunchAndLegacyUpgradeKeepBuffersHistoryAndNavigation() async throws {
        let (model, root) = try fixture(); await model.load(); let first = try XCTUnwrap(model.current)
        model.textChanged(first.id, text: "version 1.0 content 🌍"); model.mutate(first.id) { $0.language = .swift; $0.messages = [.init(role: "user", text: "legacy", provider: .claude, model: "old")] }
        model.create(title: "Second", text: "# Markdown", language: .markdown)
        _ = await model.flush(); let saved = try await BufferStore(root: root).load()
        XCTAssertEqual(saved.buffers.count, 2); XCTAssertEqual(saved.buffers.first?.language, .swift)
        XCTAssertEqual(saved.buffers.first?.messages.first?.text, "legacy")
        XCTAssertEqual(saved.buffers.first?.text, "version 1.0 content 🌍")
        // Optional new fields must not change the schema or require a destructive migration.
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("Buffers/\(first.id).json"))) as! [String: Any]
        XCTAssertEqual(raw["schemaVersion"] as? Int, 1)
    }
}

extension AuditAppTests {
    func testAsyncFormattingRejectsStaleEditAndUndoesOnce() async throws {
        let (model,_) = try fixture()
        await model.load()
        let json = "[\r\n" + String(repeating:"1,",count:15000) + "2]"
        model.create(text:json,language:.json)
        let id = try XCTUnwrap(model.selectedID)
        model.formatJSON()
        model.textChanged(id,text:"new edit")
        try await Task.sleep(for:.milliseconds(150))
        XCTAssertEqual(model.current?.text,"new edit")
        model.textChanged(id,text:json)
        let coordinator = NativeEditor.Coordinator(model:model)
        let view = NSView(frame:NSRect(x:0,y:0,width:700,height:500))
        coordinator.render(try XCTUnwrap(model.current),in:view)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        editor.undoManager?.removeAllActions()
        model.formatJSON()
        try await waitFor { model.current?.text.hasPrefix("[\n  1,") == true }
        coordinator.render(try XCTUnwrap(model.current),in:view)
        editor.undoManager?.undo()
        XCTAssertTrue(editor.string.utf8.elementsEqual(json.utf8))
        _ = await model.flush()
    }

    func testBatchedStreamDoesNotLoseTailOnErrorOrStop() async throws {
        let ai = ControlledAI(), (model,_) = try fixture(ai:ai)
        await model.load()
        model.send(prompt:"test",context:.none)
        try await waitFor { ai.continuation != nil }
        let before = try XCTUnwrap(model.current?.revision)
        for _ in 0..<200 { ai.continuation?.yield(.text("a")) }
        ai.continuation?.finish(throwing:HTTPFailure(status:500))
        try await waitFor { model.activeRequest == nil }
        XCTAssertEqual(model.current?.messages.last?.text,String(repeating:"a", count:200))
        XCTAssertEqual(model.current?.messages.last?.complete,false)
        XCTAssertLessThan(try XCTUnwrap(model.current?.revision)-before,200)
        ai.continuation = nil
        model.send(prompt:"retry",context:.none)
        try await waitFor { ai.continuation != nil }
        ai.continuation?.yield(.snapshot("partial"))
        try await Task.sleep(for:.milliseconds(10))
        model.stopAI()
        XCTAssertEqual(model.current?.messages.last?.text,"partial")
        XCTAssertEqual(model.current?.messages.last?.complete,false)
        _ = await model.flush()
    }
}

extension AuditAppTests {
    func testBarrierWaitsForLastOperationAndTransition() async {
        let barrier = OperationBarrier()
        var transitioning = true, completed = 0
        barrier.begin()
        barrier.begin()
        let first = Task { await barrier.wait { transitioning }; completed += 1 }
        let second = Task { await barrier.wait { false }; completed += 1 }
        await Task.yield()
        barrier.end()
        await Task.yield()
        XCTAssertEqual(completed,0)
        barrier.end()
        await second.value
        XCTAssertEqual(completed,1)
        transitioning = false
        barrier.stateChanged()
        await first.value
        XCTAssertEqual(completed,2)
    }
}
