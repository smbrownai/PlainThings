import XCTest
import AppKit
import PlainThingsCore
@testable import PlainThings

@MainActor
final class AppTests: XCTestCase {
    private func model() throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsAppTests-\(UUID())")
        let suite = "PlainThingsTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return AppModel(root: root, defaults: defaults)
    }
    func testBufferLifecyclePersistsLatestText() async throws {
        let model = try model(); await model.load()
        let first = try XCTUnwrap(model.current)
        model.textChanged(first.id, text: "🌍 first")
        model.create(title: "Second", text: "second", language: .markdown)
        let second = try XCTUnwrap(model.current)
        model.unpin(second.id)
        XCTAssertEqual(model.buffers.count, 2)
        model.select(first.id); XCTAssertEqual(model.current?.text, "🌍 first")
        let saved = await model.flush(); XCTAssertTrue(saved)
        let result = try await model.store.load()
        XCTAssertEqual(result.buffers.first(where: { $0.id == first.id })?.text, "🌍 first")
        XCTAssertEqual(result.buffers.first(where: { $0.id == second.id })?.language, .markdown)
    }
    func testHashtagEditAndDuplicateKeepBufferLanguageAndBlocks() async throws {
        let model = try model()
        await model.load()
        model.create(text: "one\ntwo", language: .markdown, blockBreaks: [3])
        let original = try XCTUnwrap(model.current)
        model.mutate(original.id) { $0.setHashtags(["work"]) }
        let tagged = try XCTUnwrap(model.current)
        XCTAssertEqual(tagged.contentRevision, original.contentRevision)
        model.duplicate(tagged)
        let copy = try XCTUnwrap(model.current)
        XCTAssertNotEqual(copy.id, tagged.id)
        XCTAssertEqual(copy.hashtags, ["work"])
        XCTAssertEqual(copy.blockBreaks, [3])
        XCTAssertEqual(copy.language, .markdown)
        let saved = await model.flush()
        XCTAssertTrue(saved)
    }
    func testAIResultStaysWithSourceAndRejectsStaleReplace() async throws {
        let model = try model(); await model.load()
        let first = try XCTUnwrap(model.current)
        model.textChanged(first.id, text: "original")
        let sourceNote = try XCTUnwrap(model.current)
        let source = SourceSnapshot(buffer: sourceNote, range: NSRange(location: 0, length: 8))
        let output = ChatMessage(role: "assistant", text: "result", provider: .openAI, model: "test", source: source)
        model.textChanged(first.id, text: "newer local work")
        model.create(title: "Other", text: "unrelated")
        model.apply(output, action: .selection)
        XCTAssertNotNil(model.error); XCTAssertEqual(model.current?.text, "unrelated")
        XCTAssertEqual(model.buffers.first(where: { $0.id == first.id })?.text, "newer local work")
        model.error = nil; model.apply(output, action: .append)
        XCTAssertEqual(model.current?.id, first.id); XCTAssertEqual(model.current?.text, "newer local work\nresult")
        _ = await model.flush()
    }
    func testFormattingInvalidJSONPreservesCurrentBuffer() async throws {
        let model = try model(); await model.load()
        let id = try XCTUnwrap(model.selectedID)
        model.mutate(id) { $0.language = .json }
        model.textChanged(id, text: "{bad json}"); model.formatJSON()
        XCTAssertEqual(model.current?.text, "{bad json}"); XCTAssertNotNil(model.error)
        _ = await model.flush()
    }
    func testNativeTextInsertionIsUndoableAndImagePasteIsRejected() throws {
        _ = NSApplication.shared
        let view = PlainTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.isRichText = false; view.importsGraphics = false; view.allowsUndo = true
        view.string = "original"; view.undoManager?.removeAllActions()
        view.insertText("changed", replacementRange: NSRange(location: 0, length: 8))
        XCTAssertEqual(view.string, "changed"); XCTAssertTrue(view.undoManager?.canUndo == true)
        view.undoManager?.undo(); XCTAssertEqual(view.string, "original")
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.setData(Data([1, 2, 3]), forType: .tiff)
        XCTAssertFalse(view.readSelection(from: pasteboard, type: .tiff)); XCTAssertEqual(view.string, "original")
        pasteboard.releaseGlobally()
    }
    func testHighlightingNeverChangesSource() async throws {
        _ = NSApplication.shared
        let model = try model(); let coordinator = NativeEditor.Coordinator(model: model)
        let view = PlainTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let source = "let greeting = \"🌍 hello\" // comment"
        view.string = source
        coordinator.scheduleHighlight(view, id: UUID(), language: .swift, font: .monospacedSystemFont(ofSize: 14, weight: .regular))
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(view.string, source)
        XCTAssertNotNil(view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil))
    }
}
