import XCTest
import AppKit
import CryptoKit
import SwiftUI
import Observation
import PlainThingsCore
@testable import PlainThings

@MainActor final class EditorRoutingTests: XCTestCase {
    private func fixture() async throws -> (AppModel, NSWindow, NativeEditor.Coordinator, PlainTextView, EditorHistory) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsRouting-\(UUID())")
        let suite = "PlainThingsRouting.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: defaults); await model.load()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: try XCTUnwrap(window.contentView))
        let text = try XCTUnwrap(model.editorSessions.scrollViews[try XCTUnwrap(model.selectedID)]?.documentView as? PlainTextView)
        window.makeFirstResponder(text)
        let history = EditorHistory(); history.attach(model: model, window: window)
        return (model, window, coordinator, text, history)
    }
    func testUndoCommandEnablesAfterTypingAndSurvivesRenderAndRemount() async throws {
        let (model, window, coordinator, text, history) = try await fixture()
        XCTAssertFalse(history.canUndo)
        text.insertText("typed 🌍", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(history.canUndo)
        coordinator.render(try XCTUnwrap(model.current), in: try XCTUnwrap(window.contentView))
        try await Task.sleep(for: .milliseconds(180)) // Include delayed syntax styling.
        XCTAssertTrue(history.canUndo); XCTAssertTrue(history.undoTitle.contains("Undo"))
        XCTAssertTrue(history.manager(in: window) === text.undoManager)
        history.undo(in: window)
        XCTAssertEqual(text.string, ""); XCTAssertEqual(model.current?.text, "")
        XCTAssertTrue(history.canRedo)
        history.redo(in: window); XCTAssertEqual(model.current?.text, "typed 🌍")
        let id = try XCTUnwrap(model.selectedID)
        model.unpin(id); NativeEditor.dismantleNSView(try XCTUnwrap(window.contentView), coordinator: coordinator)
        model.select(id); XCTAssertTrue(model.pinnedIDs.isEmpty)
        let remounted = NativeEditor.Coordinator(model: model)
        remounted.render(try XCTUnwrap(model.current), in: try XCTUnwrap(window.contentView))
        window.makeFirstResponder(text)
        XCTAssertTrue(history.canUndo); history.undo(in: window)
        XCTAssertEqual(model.current?.text, "")
        _ = await model.flush()
    }
    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    func testActualFindReplaceCommandUndoesBufferWhileFindFieldHasFocus() async throws {
        let (model, window, _, text, history) = try await fixture()
        text.string = "alpha alpha"; text.didChangeText(); text.undoManager?.removeAllActions()
        let pasteboard = try FindFixture.board()
        defer { pasteboard.clearContents() }
        pasteboard.clearContents(); pasteboard.setString("alpha", forType: .string)
        XCTAssertTrue(EditorCommands.find(.showReplaceInterface, target: text))
        let scroll = try XCTUnwrap(text.enclosingScrollView)
        let bar = try XCTUnwrap(scroll.findBarView)
        let fields = descendants(bar).compactMap { $0 as? NSTextField }.filter { $0.isEditable }
        XCTAssertEqual(fields.count, 2)
        let search = try XCTUnwrap(fields.first { $0 is NSSearchField } ?? fields.first)
        let replace = try XCTUnwrap(fields.first { $0 !== search })
        search.stringValue = "alpha"; _ = search.sendAction(search.action, to: search.target)
        replace.stringValue = "omega"; _ = replace.sendAction(replace.action, to: replace.target)
        XCTAssertTrue(EditorCommands.find(.replaceAll, target: text))
        XCTAssertEqual(text.string, "omega omega"); XCTAssertEqual(model.current?.text, "omega omega")
        window.makeFirstResponder(search)
        XCTAssertTrue(history.manager(in: window) === text.undoManager)
        history.undo(in: window)
        XCTAssertEqual(text.string, "alpha alpha"); XCTAssertEqual(model.current?.text, "alpha alpha")
        XCTAssertEqual(search.stringValue, "alpha"); XCTAssertEqual(replace.stringValue, "omega")
        history.redo(in: window); XCTAssertEqual(text.string, "omega omega")
        _ = await model.flush()
    }
    func testOtherTextEditorsKeepTheirOwnUndoManager() async throws {
        let (model, window, _, buffer, history) = try await fixture()
        buffer.insertText("buffer", replacementRange: .init(location: 0, length: 0))
        let prompt = PlainTextView(frame: .init(x: 0, y: 0, width: 80, height: 40)); prompt.allowsUndo = true
        window.contentView?.addSubview(prompt); window.makeFirstResponder(prompt)
        prompt.insertText("prompt", replacementRange: .init(location: 0, length: 0))
        XCTAssertTrue(history.manager(in: window) === prompt.undoManager)
        history.undo(in: window); XCTAssertEqual(prompt.string, ""); XCTAssertEqual(buffer.string, "buffer")
        _ = await model.flush()
    }
    func testIntegratedSettingsKeepsMainWindowLevelPreference() async throws {
        let (model, window, _, _, _) = try await fixture()
        let suite = "PlainThingsWindowRouting.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "alwaysOnTop")
        defaults.set(NSApp.activationPolicy() == .regular, forKey: "showInDock")
        let delegate = AppDelegate(); delegate.preferencesDefaults = defaults; delegate.mainWindow = window
        delegate.applyPreferences(); XCTAssertEqual(window.level, .floating)
        model.openSettings(); delegate.applyPreferences(); XCTAssertEqual(window.level, .floating)
        defaults.set(false, forKey: "alwaysOnTop"); delegate.applyPreferences(); XCTAssertEqual(window.level, .normal)
        model.closeSettings(); XCTAssertEqual(window.level, .normal)
        _ = await model.flush()
    }
    func testBundledJetBrainsMonoIsUsedByNativeBufferAndLicensed() async throws {
        let data = try Data(contentsOf: try XCTUnwrap(EditorFont.resourceURL))
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), "a0bf60ef0f83c5ed4d7a75d45838548b1f6873372dfac88f71804491898d138f")
        let license = try String(contentsOf: try XCTUnwrap(EditorFont.resourceURL).deletingLastPathComponent().appendingPathComponent("OFL.txt"), encoding: .utf8)
        XCTAssertTrue(license.contains("SIL OPEN FONT LICENSE"))
        let (model, _, _, text, _) = try await fixture()
        XCTAssertEqual(text.font?.fontName, "JetBrainsMono-Regular")
        XCTAssertEqual(EditorFont.font(size: 20).pointSize, 20)
        XCTAssertEqual((text.typingAttributes[.font] as? NSFont)?.fontName, "JetBrainsMono-Regular")
        _ = await model.flush()
    }
}
