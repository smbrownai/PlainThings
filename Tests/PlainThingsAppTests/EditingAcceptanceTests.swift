import XCTest
import AppKit
import PlainThingsCore
@testable import PlainThings

@MainActor final class EditingAcceptanceTests: XCTestCase {
    func testNativeFindMenuRoutesSearchAndReplacementInterface() throws {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        let text = PlainTextView(frame: scroll.bounds)
        text.isRichText = false; text.allowsUndo = true; text.usesFindBar = true
        text.string = "alpha 🌍 beta alpha"; scroll.documentView = text
        let pasteboard = try FindFixture.board()
        defer { pasteboard.clearContents() }
        text.setSelectedRange(NSRange(location: 0, length: 5))
        XCTAssertTrue(EditorCommands.find(.setSearchString, target: text))
        XCTAssertEqual(pasteboard.string(forType: .string), "alpha")
        text.setSelectedRange(NSRange(location: 0, length: 5))
        XCTAssertTrue(EditorCommands.find(.nextMatch, target: text))
        XCTAssertEqual(text.selectedRange(), NSRange(location: 14, length: 5))
        XCTAssertTrue(EditorCommands.find(.previousMatch, target: text))
        XCTAssertEqual(text.selectedRange(), NSRange(location: 0, length: 5))
        XCTAssertTrue(EditorCommands.find(.showReplaceInterface, target: text))
        XCTAssertTrue(scroll.isFindBarVisible)
        text.insertText("changed", replacementRange: text.selectedRange())
        XCTAssertEqual(text.string, "changed 🌍 beta alpha")
        text.undoManager?.undo(); XCTAssertEqual(text.string, "alpha 🌍 beta alpha")
    }
    func testMultilineIndentOutdentUnicodeAndUndo() {
        _ = NSApplication.shared
        let text = PlainTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        text.isRichText = false; text.allowsUndo = true
        text.string = "🌍 first\nsecond\nthird"
        let original = text.string; text.undoManager?.removeAllActions()
        text.setSelectedRange(NSRange(location: 0, length: 16))
        text.insertTab(nil)
        XCTAssertEqual(text.string, "\t🌍 first\n\tsecond\nthird")
        text.undoManager?.undo(); XCTAssertEqual(text.string, original)
        text.undoManager?.redo(); XCTAssertEqual(text.string, "\t🌍 first\n\tsecond\nthird")
        text.setSelectedRange(NSRange(location: 0, length: 18))
        text.outdentBufferText(nil); XCTAssertEqual(text.string, original)
        text.string = "    🌍 text"; text.setSelectedRange(NSRange(location: 6, length: 0))
        text.insertBacktab(nil); XCTAssertEqual(text.string, "🌍 text")
        XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 0))
    }
    func testAllLanguageTextRoundTripsAndUnpinnedBuffersStayUnpinned() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsEditing-\(UUID())")
        let suite = "PlainThingsEditing.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: defaults); await model.load()
        let first = try XCTUnwrap(model.selectedID)
        for language in Language.allCases {
            let source = "🌍 café 日本語\n\t\"literal\"\n"
            let path = root.appendingPathComponent("sample.\(language.fileExtension)")
            try Data(source.utf8).write(to: path, options: .atomic)
            let imported = try TextFiles.decode(Data(contentsOf: path))
            XCTAssertEqual(imported, source); XCTAssertEqual(Language.fromExtension(path.pathExtension), language)
            model.create(title: language.rawValue, text: imported, language: language)
            model.unpin(try XCTUnwrap(model.selectedID))
        }
        model.unpin(first)
        XCTAssertNotNil(model.selectedID); XCTAssertTrue(model.pinnedIDs.isEmpty)
        XCTAssertEqual(model.buffers.count, Language.allCases.count + 1)
        let saved = await model.flush(); XCTAssertTrue(saved)
        let reloaded = try await model.store.load(); XCTAssertEqual(reloaded.buffers.count, Language.allCases.count + 1)
    }
}
