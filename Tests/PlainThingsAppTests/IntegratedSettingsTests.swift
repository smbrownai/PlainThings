import XCTest
import AppKit
import SwiftUI
import PlainThingsCore
@testable import PlainThings

@MainActor final class IntegratedSettingsTests: XCTestCase {
    private func fixture() async throws -> (AppModel, UserDefaults) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsIntegratedSettings-\(UUID())")
        let suite = "PlainThingsIntegratedSettings.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: defaults); await model.load(); return (model, defaults)
    }
    func testSettingsBackPreservesBufferSessionUndoSelectionAndPrompt() async throws {
        let (model, defaults) = try await fixture(); let id = try XCTUnwrap(model.selectedID)
        let host = NSHostingView(rootView: MainView(model: model).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1000, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        XCTAssertFalse(editor.isContinuousSpellCheckingEnabled)
        defaults.set(true, forKey: "checkSpelling")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(editor.isContinuousSpellCheckingEnabled)
        XCTAssertFalse(editor.isAutomaticSpellingCorrectionEnabled)
        editor.undoManager?.removeAllActions()
        editor.insertText("session 🌍", replacementRange: .init(location: 0, length: 0))
        editor.setSelectedRange(.init(location: 0, length: 7)); model.aiPrompt = "unsent prompt"
        let existingWindows = NSApp.windows
        model.openSettings(); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.showSettings)
        // Transient system Find-indicator windows may disappear during this check.
        // Settings must not introduce a new window and must use the original host.
        XCTAssertTrue(NSApp.windows.allSatisfy { candidate in existingWindows.contains { $0 === candidate } })
        XCTAssertTrue(host.window === window)
        XCTAssertEqual(model.selectedID, id); XCTAssertEqual(model.current?.text, "session 🌍")
        model.closeSettings(); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.editorSessions.scrollViews[id]?.documentView === editor)
        XCTAssertEqual(editor.selectedRange(), .init(location: 0, length: 7))
        XCTAssertEqual(model.aiPrompt, "unsent prompt"); XCTAssertTrue(editor.undoManager?.canUndo == true)
        editor.undoManager?.undo(); XCTAssertEqual(model.current?.text, "")
        _ = await model.flush()
    }
    func testSettingsRoutesConnectionsAndDismissesWorkspaceSheets() async throws {
        let (model, _) = try await fixture()
        model.showGitHub = true; model.showTrash = true; model.showSwitcher = true
        model.requestRename(try XCTUnwrap(model.selectedID))
        model.openSettings(.connections)
        XCTAssertTrue(model.showSettings); XCTAssertEqual(model.settingsPage, .connections)
        XCTAssertFalse(model.showGitHub); XCTAssertFalse(model.showTrash); XCTAssertFalse(model.showSwitcher); XCTAssertNil(model.renameTarget)
        model.closeSettings(); model.openSettings(); XCTAssertEqual(model.settingsPage, .connections)
        model.select(try XCTUnwrap(model.selectedID)); XCTAssertFalse(model.showSettings)
        _ = await model.flush()
    }
    func testSharedBufferActionsTargetUnselectedTabAndUseRecentlyDeleted() async throws {
        let (model, _) = try await fixture()
        let first = try XCTUnwrap(model.selectedID); model.textChanged(first, text: "first text 🌍")
        model.mutate(first) { $0.language = .swift }
        model.create(title: "Second", text: "second text"); let second = try XCTUnwrap(model.selectedID)
        model.requestRename(first); XCTAssertEqual(model.renameTarget?.id, first); XCTAssertEqual(model.selectedID, second)
        model.mutate(try XCTUnwrap(model.renameTarget?.id)) { $0.title = "Renamed" }; model.renameTarget = nil
        model.duplicateBuffer(first)
        XCTAssertEqual(model.current?.title, "Renamed copy"); XCTAssertEqual(model.current?.text, "first text 🌍"); XCTAssertEqual(model.current?.language, .swift)
        model.select(second); model.requestDelete(first)
        XCTAssertEqual(model.deleteTarget?.id, first); XCTAssertEqual(model.buffers.count, 3)
        await model.delete(try XCTUnwrap(model.deleteTarget)); model.deleteTarget = nil
        XCTAssertEqual(model.current?.id, second); XCTAssertEqual(model.current?.text, "second text")
        let deleted = try await model.store.deleted(); XCTAssertTrue(deleted.contains { $0.id == first && $0.text == "first text 🌍" })
        _ = await model.flush()
    }
    func testSettingsSearchFindsExistingControlsWithoutAddingAccountPages() {
        XCTAssertEqual(SettingsPage.allCases.count, 5)
        for (query, page) in [("blink", SettingsPage.editor), ("font size", .editor), ("dark", .appearance), ("Dock", .general), ("Claude", .connections), ("Gist", .connections), ("local library", .storage)] {
            XCTAssertTrue(page.matches(query)); XCTAssertFalse(SettingsPage.allCases.filter { $0.matches(query) }.isEmpty)
        }
        XCTAssertTrue(SettingsPage.allCases.allSatisfy { $0.matches(" ") })
        XCTAssertTrue(SettingsPage.allCases.filter { $0.matches("no-such-option") }.isEmpty)
    }
    func testSettingsUndoDoesNotRouteIntoHiddenBuffer() async throws {
        let (model, _) = try await fixture()
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: try XCTUnwrap(window.contentView))
        let buffer = try XCTUnwrap(model.editorSessions.scrollViews[try XCTUnwrap(model.selectedID)]?.documentView as? PlainTextView)
        window.makeFirstResponder(buffer); buffer.insertText("buffer", replacementRange: .init(location: 0, length: 0))
        let history = EditorHistory(); history.attach(model: model, window: window)
        model.openSettings(); XCTAssertNil(history.manager(in: window))
        let field = NSTextView(frame: .init(x: 0, y: 0, width: 200, height: 40)); field.allowsUndo = true
        window.contentView?.addSubview(field); window.makeFirstResponder(field)
        field.insertText("settings search", replacementRange: .init(location: 0, length: 0))
        history.undo(in: window); XCTAssertEqual(field.string, ""); XCTAssertEqual(buffer.string, "buffer")
        _ = await model.flush()
    }
    func testSettingsLayoutPreviewsLightDarkAndSmallWindow() async throws {
        let (_, defaults) = try await fixture()
        for (page, scheme, size, name) in [
            (SettingsPage.general, ColorScheme.light, NSSize(width: 1180, height: 700), "settings-light"),
            (.editor, .dark, .init(width: 1180, height: 700), "settings-dark"),
            (.appearance, .light, .init(width: 700, height: 450), "settings-small")
        ] {
            let host = NSHostingView(rootView: SettingsView(page: .constant(page), onBack: {}).defaultAppStorage(defaults).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            host.frame = .init(origin: .zero, size: size); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(70))
            XCTAssertEqual(host.bounds.size, size)
            if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"], let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
        }
    }
}
