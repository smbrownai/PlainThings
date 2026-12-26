import XCTest
import AppKit
@testable import PlainThings

@MainActor
final class EditorSettingsTests: XCTestCase {
    private func editor(_ text: String = "") -> PlainTextView {
        _ = NSApplication.shared
        let view = PlainTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        view.isRichText = false; view.isEditable = true; view.allowsUndo = true
        view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        view.string = text; view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        view.undoManager?.removeAllActions(); return view
    }
    func testBlockInsertionSelectionAndUndo() throws {
        let view = editor("🌍 first\nlast")
        view.blocks.attach(try XCTUnwrap(view.textStorage), manager: view.undoManager)
        view.blocks.set([8])
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.newBlock()
        XCTAssertEqual(view.string, "🌍 first\n\nlast")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 9, length: 0))
        XCTAssertEqual(view.blocks.breaks, [8, 9])
        view.undoManager?.undo()
        XCTAssertEqual(view.string, "🌍 first\nlast")
        XCTAssertEqual(view.blocks.breaks, [8])
        view.undoManager?.redo()
        XCTAssertEqual(view.blocks.breaks, [8, 9])
        view.setSelectedRange(NSRange(location: 2, length: 0))
        view.selectAll(nil)
        XCTAssertEqual(view.selectedRange(), NSRange(location: 0, length: 8))
        view.selectAll(nil)
        XCTAssertEqual(view.selectedRange().length, view.string.utf16.count)
        view.undoManager?.removeAllActions()
        view.insertText("x", replacementRange: NSRange(location: 7, length: 3))
        XCTAssertTrue(view.blocks.breaks.isEmpty)
        view.undoManager?.undo()
        XCTAssertEqual(view.blocks.breaks, [8, 9])
    }

    func testBracketPairsAndSkippingExistingCloser() {
        for (open, close) in [("(", ")"), ("[", "]"), ("{", "}")] {
            let view = editor()
            XCTAssertTrue(view.handleTypedCharacter(open)); XCTAssertEqual(view.string, open + close)
            XCTAssertEqual(view.selectedRange(), NSRange(location: 1, length: 0))
            XCTAssertTrue(view.handleTypedCharacter(close)); XCTAssertEqual(view.string, open + close)
            XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 0))
        }
    }
    func testKeyboardInputUsesPairingWhileDirectInsertionDoesNot() throws {
        let view = editor()
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33))
        view.keyDown(with: event); XCTAssertEqual(view.string, "[]")
        view.insertText("'", replacementRange: view.selectedRange()); XCTAssertEqual(view.string, "[']")
    }
    func testUnicodeSelectionWrapIsUndoable() {
        let view = editor("a🌍b"); view.setSelectedRange(NSRange(location: 1, length: 2))
        XCTAssertTrue(view.handleTypedCharacter("[")); XCTAssertEqual(view.string, "a[🌍]b")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 2))
        view.undoManager?.undo(); XCTAssertEqual(view.string, "a🌍b")
    }
    func testQuotesRespectContractionsAndEscapes() {
        for quote in ["'", "\""] {
            let view = editor(); XCTAssertTrue(view.handleTypedCharacter(quote)); XCTAssertEqual(view.string, quote + quote)
            XCTAssertTrue(view.handleTypedCharacter(quote)); XCTAssertEqual(view.string, quote + quote)
            let escaped = editor("\\"); XCTAssertFalse(escaped.handleTypedCharacter(quote)); XCTAssertEqual(escaped.string, "\\")
        }
        let contraction = editor("don"); XCTAssertFalse(contraction.handleTypedCharacter("'")); XCTAssertEqual(contraction.string, "don")
    }
    func testPairingOptionsAreIndependent() {
        let view = editor(); view.autoCloseBrackets = false
        XCTAssertFalse(view.handleTypedCharacter("(")); XCTAssertTrue(view.handleTypedCharacter("\""))
        view.string = ""; view.setSelectedRange(NSRange(location: 0, length: 0))
        view.autoCloseBrackets = true; view.autoCloseQuotes = false
        XCTAssertFalse(view.handleTypedCharacter("'")); XCTAssertTrue(view.handleTypedCharacter("[")); XCTAssertEqual(view.string, "[]")
    }
    func testEmptyPairDeletionAndUndo() {
        let view = editor("🌍()"); view.setSelectedRange(NSRange(location: 3, length: 0))
        view.deleteBackward(nil); XCTAssertEqual(view.string, "🌍")
        view.undoManager?.undo(); XCTAssertEqual(view.string, "🌍()")
        view.autoCloseBrackets = false; view.setSelectedRange(NSRange(location: 3, length: 0))
        view.deleteBackward(nil); XCTAssertEqual(view.string, "🌍)")
    }
    func testPasteAndProgrammaticEditsRemainLiteral() {
        let view = editor()
        view.insertText("(", replacementRange: view.selectedRange()); XCTAssertEqual(view.string, "(")
        let pasteboard = NSPasteboard.withUniqueName(); defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.setString("\"[", forType: .string))
        XCTAssertTrue(view.readSelection(from: pasteboard, type: .string)); XCTAssertEqual(view.string, "(\"[")
    }
    func testMarkedIMETextBypassesPairing() {
        let view = editor()
        view.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(view.hasMarkedText()); let original = view.string
        XCTAssertFalse(view.handleTypedCharacter("(")); XCTAssertEqual(view.string, original)
        view.unmarkText()
    }
    func testUnderlineCursorGeometryAndNativeSelectionFocusBehavior() throws {
        let font=EditorFont.font(size:20), caret=NSRect(x:30,y:45,width:1,height:26)
        let rect=EditorCursorView.drawingRect(for:caret,shape:.underline,font:font)
        XCTAssertEqual(rect.minX,30);XCTAssertEqual(rect.maxY,caret.maxY);XCTAssertEqual(rect.height,2)
        XCTAssertEqual(rect.width,(" " as NSString).size(withAttributes:[.font:font]).width,accuracy:0.01)
        let view=editor("abc"),window=TestKeyWindow(contentRect:view.frame,styleMask:[.titled],backing:.buffered,defer:false)
        defer{window.contentView=nil};window.contentView=view;XCTAssertTrue(window.makeFirstResponder(view))
        view.configureEditor(autoCloseBrackets:true,autoCloseQuotes:true,shape:.underline,blinkRate:.off)
        view.setSelectedRange(NSRange(location:1,length:0))
        let cursor=try XCTUnwrap(view.subviews.first{$0 is EditorCursorView})
        XCTAssertFalse(cursor.isHidden);XCTAssertEqual(cursor.frame.height,2);XCTAssertGreaterThan(cursor.frame.width,2)
        view.insertText("x",replacementRange:view.selectedRange());XCTAssertEqual(view.string,"axbc")
        view.undoManager?.undo();XCTAssertEqual(view.string,"abc")
        view.setSelectedRange(NSRange(location:0,length:2));XCTAssertTrue(cursor.isHidden)
        view.setSelectedRange(NSRange(location:1,length:0));XCTAssertFalse(cursor.isHidden)
        window.actsKey=false;view.updateInsertionPointStateAndRestartTimer(false);XCTAssertTrue(cursor.isHidden)
    }
    func testBlinkOffIsSteadyAndFocusLossStopsTimer() {
        let clock = CursorBlinkController(); var changes: [Bool] = []; clock.onChange = { changes.append($0) }
        clock.configure(rate: .off); clock.setActive(true)
        XCTAssertTrue(clock.visible); XCTAssertFalse(clock.isRunning)
        clock.tick(); XCTAssertTrue(clock.visible); XCTAssertEqual(changes, [true])
        clock.configure(rate: .fast); XCTAssertTrue(clock.isRunning); XCTAssertEqual(clock.rate.interval, 0.25)
        clock.tick(); XCTAssertFalse(clock.visible)
        clock.setActive(false); XCTAssertFalse(clock.isRunning); clock.tick(); XCTAssertFalse(clock.visible)
        clock.setActive(true); XCTAssertTrue(clock.visible); clock.setActive(false)
    }
    func testCursorShapesSelectionsAndFocusWithoutShowingWindow() throws {
        let view = editor("abc")
        let window = TestKeyWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.contentView = nil }
        window.contentView = view; XCTAssertTrue(window.makeFirstResponder(view))
        view.configureEditor(autoCloseBrackets: true, autoCloseQuotes: true, shape: .line, blinkRate: .off)
        view.setSelectedRange(NSRange(location: 1, length: 0))
        let cursor = try XCTUnwrap(view.subviews.first { $0 is EditorCursorView })
        XCTAssertFalse(cursor.isHidden); XCTAssertEqual(cursor.frame.width, 2, accuracy: 0.01)
        let lineHeight = cursor.frame.height
        view.configureEditor(autoCloseBrackets: true, autoCloseQuotes: true, shape: .block, blinkRate: .off)
        XCTAssertGreaterThan(cursor.frame.width, 2); XCTAssertEqual(cursor.frame.height, lineHeight)
        view.insertText("x", replacementRange: view.selectedRange()); XCTAssertEqual(view.string, "axbc")
        view.setSelectedRange(NSRange(location: 0, length: 2)); XCTAssertTrue(cursor.isHidden)
        view.setSelectedRange(NSRange(location: 1, length: 0)); XCTAssertFalse(cursor.isHidden)
        window.actsKey = false; view.updateInsertionPointStateAndRestartTimer(false); XCTAssertTrue(cursor.isHidden)
    }
}

private final class TestKeyWindow: NSWindow {
    var actsKey = true
    override var isKeyWindow: Bool { actsKey }
}

@MainActor
final class AppPreferenceTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let suite = "PlainThingsSettingsTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        AppPreferences.registerDefaults(in: defaults); return defaults
    }
    func testIndependentDockAndMenuBarPreferencesSurviveReload() {
        let defaults = defaults()
        for dock in [true, false] {
            for menu in [true, false] {
                defaults.set(dock, forKey: "showInDock"); defaults.set(menu, forKey: "showInMenuBar")
                let preferences = AppPreferences(defaults: defaults)
                XCTAssertEqual(preferences.showInDock, dock); XCTAssertEqual(preferences.showInMenuBar, menu)
                XCTAssertEqual(preferences.activationPolicy, dock ? .regular : .accessory)
            }
        }
    }
    func testFloatingLevelAndColorThemeResolution() {
        _ = NSApplication.shared
        let defaults = defaults()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        defaults.set(true, forKey: "alwaysOnTop"); AppPreferences(defaults: defaults).apply(to: window)
        XCTAssertEqual(window.level, .floating)
        defaults.set(false, forKey: "alwaysOnTop"); AppPreferences(defaults: defaults).apply(to: window)
        XCTAssertEqual(window.level, .normal)
        for (value, name) in [("Light", NSAppearance.Name.aqua), ("Dark", .darkAqua)] {
            defaults.set(value, forKey: "appearance"); XCTAssertEqual(AppPreferences(defaults: defaults).appAppearance?.name, name)
        }
        defaults.set("System", forKey: "appearance"); XCTAssertNil(AppPreferences(defaults: defaults).appAppearance)
    }
}
