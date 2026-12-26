import XCTest
import AppKit
import PlainThingsCore
@testable import PlainThings

@MainActor final class ApplicationMenusTests: XCTestCase {
    func testNativeMenusKeepWindowActionsAndRouteUndoRedoToLiveBuffer() async throws {
        _ = NSApplication.shared
        let previous = (NSApp.mainMenu, NSApp.windowsMenu, NSApp.servicesMenu, NSApp.helpMenu)
        defer { NSApp.mainMenu=previous.0;NSApp.windowsMenu=previous.1;NSApp.servicesMenu=previous.2;NSApp.helpMenu=previous.3 }
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsNativeMenusTest-\(UUID())"),suite="PlainThingsNativeMenusTest.\(UUID())"
        let defaults=UserDefaults(suiteName:suite)!,model=AppModel(root:root,defaults:defaults)
        await model.load();let owner=AppDelegate();owner.model=model;owner.preferencesDefaults=defaults
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:450),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;defer{window.close()}
        addTeardownBlock {try? FileManager.default.removeItem(at:root);defaults.removePersistentDomain(forName:suite)}
        owner.mainWindow=window;owner.history.attach(model:model,window:window)
        let coordinator=NativeEditor.Coordinator(model:model)
        coordinator.render(try XCTUnwrap(model.current),in:try XCTUnwrap(window.contentView))
        let text=try XCTUnwrap(model.editorSessions.scrollViews[model.selectedID!]?.documentView as? PlainTextView)
        window.makeFirstResponder(text)
        let menus=ApplicationMenus(owner:owner)
        let scroll = try XCTUnwrap(text.enclosingScrollView)
        window.makeFirstResponder(nil)
        let find = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "f",
            charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertTrue(NSApp.mainMenu?.performKeyEquivalent(with: find) == true)
        XCTAssertTrue(scroll.isFindBarVisible)
        EditorCommands.find(.hideFindInterface, target: text)
        window.makeFirstResponder(text)
        let view = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "View")?.submenu)
        let top = try XCTUnwrap(view.item(withTitle: "Always on Top"))
        XCTAssertEqual(top.keyEquivalent, "t")
        XCTAssertEqual(top.keyEquivalentModifierMask, [.control, .option, .command])
        for enabled in [true, false] {
            view.performActionForItem(at: view.index(of: top))
            XCTAssertTrue(menus.validateMenuItem(top))
            XCTAssertEqual(top.state, enabled ? .on : .off)
            XCTAssertEqual(defaults.bool(forKey: "alwaysOnTop"), enabled)
            XCTAssertEqual(window.level, enabled ? .floating : .normal)
        }
        let custom = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .command],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "k",
            charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))
        let shortcut = try XCTUnwrap(WorkspaceShortcut(event: custom))
        XCTAssertEqual(shortcut.label, "⌃⌘K")
        XCTAssertEqual(WorkspaceShortcut(shortcut.stored), shortcut)
        XCTAssertNotNil(WorkspaceShortcut(event: find)?.conflict(in: NSApp.mainMenu))
        defaults.set(shortcut.stored, forKey: "topShortcut")
        menus.updateTopShortcut()
        XCTAssertTrue(NSApp.mainMenu?.performKeyEquivalent(with: custom) == true)
        XCTAssertEqual(window.level, .floating)
        defaults.set("Disabled", forKey: "topShortcut")
        menus.updateTopShortcut()
        XCTAssertEqual(top.keyEquivalent, "")
        XCTAssertEqual(window.level, .floating)
        XCTAssertEqual(NSApp.mainMenu?.items.map(\.title),["Plain Things","File","Edit","View","Buffer","Window","Help"])
        let sizing=try XCTUnwrap(NSApp.windowsMenu)
        XCTAssertTrue(sizing.items.contains{$0.action == #selector(NSWindow.performMiniaturize(_:)) && $0.keyEquivalent == "m"})
        XCTAssertTrue(sizing.items.contains{$0.action == #selector(NSWindow.performZoom(_:))})
        let application=try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        XCTAssertEqual(application.items.filter{$0.title == "Quit Plain Things" && $0.keyEquivalent == "q"}.count,1)
        let edit=try XCTUnwrap(NSApp.mainMenu?.items.first{$0.title == "Edit"}?.submenu)
        edit.update()
        XCTAssertFalse(try XCTUnwrap(edit.items.first { $0.title.hasPrefix("Undo") }).isEnabled)
        text.insertText("typed source",replacementRange:NSRange(location:0,length:0));text.breakUndoCoalescing()
        let undo=try XCTUnwrap(edit.items.first{$0.title.hasPrefix("Undo")})
        edit.update()
        XCTAssertTrue(undo.isEnabled)
        XCTAssertEqual(undo.title,owner.history.undoTitle)
        XCTAssertTrue(menus.validateMenuItem(undo));edit.performActionForItem(at:edit.items.firstIndex(of:undo)!)
        XCTAssertEqual(model.current?.text,"")
        let redo=try XCTUnwrap(edit.items.first{$0.title.hasPrefix("Redo")})
        edit.update()
        XCTAssertTrue(redo.isEnabled)
        XCTAssertEqual(redo.title,owner.history.redoTitle)
        XCTAssertTrue(menus.validateMenuItem(redo));edit.performActionForItem(at:edit.items.firstIndex(of:redo)!)
        XCTAssertEqual(model.current?.text,"typed source")
        model.isShielded=true;XCTAssertFalse(menus.validateMenuItem(undo))
        edit.performActionForItem(at:edit.items.firstIndex(of:undo)!)
        XCTAssertEqual(model.current?.text,"typed source")
        model.isShielded=false;_ = await model.flush()
    }
}
