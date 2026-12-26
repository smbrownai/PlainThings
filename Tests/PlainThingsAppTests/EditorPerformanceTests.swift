import XCTest
import AppKit
import CryptoKit
import PlainThingsCore
@testable import PlainThings

@MainActor final class EditorPerformanceTests: XCTestCase {
    func testEncryptedTenMiBAndHundredNoteConversionUnlockLoadAndSave() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_PERFORMANCE"] == "1" else { throw XCTSkip("Opt-in encrypted storage benchmark.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsEncryptedPerformance-\(UUID())")
        let store = BufferStore(root: root)
        addTeardownBlock { await store.closeProtectedLibrary(); try? FileManager.default.removeItem(at: root) }
        let text = String(repeating: "a", count: 10 * 1024 * 1024)
        var large = NoteBuffer(title: "Synthetic large buffer", text: text)
        try await store.save(large)
        for index in 0..<100 { try await store.save(NoteBuffer(title: "Synthetic \(index)", text: String(repeating: "ordinary text\n", count: 100))) }
        let key = SymmetricKey(size: .bits256), recovery = LibraryRecoveryKey(), id = UUID()
        let protection = LibraryProtection(libraryID: id, recoveryWrappedKey: try recovery.wrap(key, libraryID: id))
        let start = Date(); try await store.enableEncryption(protection, key: key)
        let conversion = Date().timeIntervalSince(start)
        await store.lock()
        let unlockStart = Date(); try await store.unlock(key: key)
        let unlock = Date().timeIntervalSince(unlockStart)
        let loadStart = Date(); let library = try await store.load()
        let load = Date().timeIntervalSince(loadStart)
        XCTAssertEqual(library.buffers.count, 101); XCTAssertEqual(library.buffers.first(where: { $0.id == large.id })?.text, text)
        large.text += "edited"; large.touch(content: true)
        let saveStart = Date(); try await store.save(large)
        let save = Date().timeIntervalSince(saveStart)
        XCTAssertTrue(LibraryCipher.isEncrypted(try Data(contentsOf: root.appendingPathComponent("Buffers/\(large.id.uuidString).json"))))
        try await store.configureVersionHistory(.init(enabled:true))
        let historyStart=Date();_ = try await store.checkpoint(large,reason:.initial)
        let checkpointTime=Date().timeIntervalSince(historyStart)
        large.text += " history edit";large.touch(content:true)
        _ = try await store.checkpoint(large,label:"large checkpoint",reason:.saved)
        let historyReadStart=Date(),versions=try await store.versions(large.id)
        let saved=try XCTUnwrap(versions.first),content=try await store.versionContent(saved)
        XCTAssertEqual(content.text,large.text);XCTAssertEqual(versions.count,2)
        let historyReadTime=Date().timeIntervalSince(historyReadStart)
        try await store.retainVersions()
        let historyState=try await store.versionHistoryState()
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            let report: [String: Any] = ["scope": "temporary synthetic encrypted storage; excludes native authentication and UI", "buffer_bytes": text.utf8.count, "ordinary_notes": 100, "conversion_seconds": conversion, "unlock_validation_seconds": unlock, "library_load_seconds": load, "large_save_with_previous_seconds": save, "history_checkpoint_seconds":checkpointTime, "history_list_and_read_seconds":historyReadTime, "two_version_archive_bytes":historyState.bytes]
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output).appendingPathComponent("encrypted-performance.json"), options: .atomic)
        }
    }
    func testTenMiBEditorTypingSearchSwitchingAndHundredNoteLibrary() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_PERFORMANCE"] == "1" else { throw XCTSkip("Opt-in benchmark; run separately from functional regressions.") }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsPerformance-\(UUID())")
        let suite = "PlainThingsPerformance.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: defaults); await model.load()
        let noteID = try XCTUnwrap(model.selectedID)
        let text = String(repeating: "alpha beta gamma delta 0123456789\n", count: 327_680)
        let tenMiB = String(text.prefix(10 * 1024 * 1024))
        XCTAssertEqual(tenMiB.utf8.count, 10 * 1024 * 1024)
        model.textChanged(noteID, text: tenMiB)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let coordinator = NativeEditor.Coordinator(model: model)
        let opened = Date(); coordinator.render(try XCTUnwrap(model.current), in: container); container.layoutSubtreeIfNeeded()
        let openTime = Date().timeIntervalSince(opened)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[noteID]?.documentView as? PlainTextView)
        var edits: [Double] = []
        for _ in 0..<20 {
            let began = Date(); editor.insertText("x", replacementRange: NSRange(location: 10, length: 0))
            coordinator.render(try XCTUnwrap(model.current), in: container); edits.append(Date().timeIntervalSince(began))
        }
        let searchStart = Date(); let found = (editor.string as NSString).range(of: "gamma", options: .backwards)
        let searchTime = Date().timeIntervalSince(searchStart); XCTAssertNotEqual(found.location, NSNotFound)
        let findPasteboard = try FindFixture.board()
        defer { findPasteboard.clearContents() }
        editor.setSelectedRange((editor.string as NSString).range(of: "gamma"))
        editor.editorFind.perform(.setSearchString)
        let nativeFindStart = Date(); editor.editorFind.perform(.nextMatch)
        let nativeFindTime = Date().timeIntervalSince(nativeFindStart)
        XCTAssertEqual((editor.string as NSString).substring(with: editor.selectedRange()), "gamma")
        XCTAssertFalse(editor.editorFind.highlightRects.isEmpty)
        for index in 0..<100 { model.create(title: "Note \(index)", text: String(repeating: "ordinary note \(index) text\n", count: 100)) }
        let saved = await model.flush(); XCTAssertTrue(saved)
        let loadStart = Date(); let loaded = try await BufferStore(root: root).load(); let loadTime = Date().timeIntervalSince(loadStart)
        XCTAssertEqual(loaded.buffers.count, 101)
        let switchStart = Date()
        for note in model.buffers.suffix(10) { model.select(note.id); coordinator.render(note, in: container) }
        model.select(noteID); coordinator.render(try XCTUnwrap(model.current), in: container)
        let switchTime = Date().timeIntervalSince(switchStart)
        let librarySearch = Date(); let matches = model.buffers.filter { $0.text.localizedCaseInsensitiveContains("ordinary note 99") }
        let librarySearchTime = Date().timeIntervalSince(librarySearch); XCTAssertEqual(matches.count, 1)
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        let report: [String: Any] = ["scope": "native editor assembly/layout, not onscreen first-paint or clean-machine launch",
            "buffer_bytes": tenMiB.utf8.count, "ordinary_notes": 100, "open_seconds": openTime,
            "typing_max_seconds": edits.max() ?? 0, "typing_mean_seconds": edits.reduce(0, +) / Double(edits.count),
            "backward_find_seconds": searchTime, "native_find_next_seconds": nativeFindTime, "library_load_seconds": loadTime,
            "eleven_switches_seconds": switchTime, "library_search_seconds": librarySearchTime,
            "peak_resident_bytes_test_process": usage.ru_maxrss]
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output).appendingPathComponent("performance.json"), options: .atomic)
        }
        print("Native editor benchmark: \(report)")
        XCTAssertLessThan(openTime, 2.0, "Native editor assembly exceeded the specification's two-second target")
        XCTAssertLessThan(edits.max() ?? 0, 0.2, "A typing update took more than 200 ms")
    }
}
