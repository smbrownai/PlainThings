import XCTest
import AppKit
import SwiftUI
import PlainThingsCore
@testable import PlainThings

@MainActor final class ColorThemeTests: XCTestCase {
    private func fixture() async -> (AppModel, UserDefaults, String) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsTheme-\(UUID())")
        let suite = "PlainThingsTheme.\(UUID())", defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        AppPreferences.registerDefaults(in: defaults)
        let model = AppModel(root: root, defaults: defaults); await model.load()
        model.create(title: "Example.swift", text: "// A quiet place for working notes.\nstruct Note {\n    let title: String\n    let pinned: Bool\n}\n\nlet note = Note(\n    title: \"Morning notes\",\n    pinned: true\n)\n\nlet count = 3\nprint(note.title)\n", language: .swift)
        return (model, defaults, suite)
    }
    private func resolved(_ color: NSColor, _ appearance: NSAppearance.Name) throws -> NSColor {
        var result: NSColor?
        try XCTUnwrap(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance { result = color.usingColorSpace(.sRGB) }
        return try XCTUnwrap(result)
    }
    private func ratio(_ a: NSColor, _ b: NSColor) -> Double {
        func lum(_ c: NSColor) -> Double {
            func f(_ x: CGFloat) -> Double { let x = Double(x); return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(c.redComponent) + 0.7152 * f(c.greenComponent) + 0.0722 * f(c.blueComponent)
        }
        let x = lum(a), y = lum(b); return (max(x,y) + 0.05) / (min(x,y) + 0.05)
    }
    func testCatalogPersistenceAndOriginalPreferencesRemainCompatible() async throws {
        let (model, defaults, suite) = await fixture()
        XCTAssertEqual(ColorTheme.allCases.map(\.rawValue), ["System", "Light", "Dark", "Novel", "Man Page", "Homebrew", "Pro", "Ocean", "Red Sands", "Grass"])
        XCTAssertEqual(defaults.string(forKey: "appearance"), "System")
        XCTAssertEqual(ColorTheme.saved("future theme"), .system)
        XCTAssertNil(ColorTheme.system.nativeAppearance)
        XCTAssertEqual(defaults.string(forKey: "editorFont"), EditorFontChoice.jetBrainsMono.rawValue)
        for theme in ColorTheme.allCases {
            defaults.set(theme.rawValue, forKey: "appearance"); AppPreferences.registerDefaults(in: defaults)
            XCTAssertEqual(UserDefaults(suiteName: suite)?.string(forKey: "appearance"), theme.rawValue)
            XCTAssertEqual(AppPreferences(defaults: defaults).appAppearance?.name, theme.nativeAppearance?.name)
            XCTAssertEqual(defaults.string(forKey: "editorFont"), EditorFontChoice.jetBrainsMono.rawValue)
        }
        XCTAssertEqual(ColorTheme.novel.nativeAppearance?.name, .aqua)
        XCTAssertEqual(ColorTheme.manPage.nativeAppearance?.name, .aqua)
        for theme in [ColorTheme.homebrew, .pro, .ocean, .redSands, .grass] { XCTAssertEqual(theme.nativeAppearance?.name, .darkAqua) }
        _ = await model.flush()
    }
    func testRemovedSilverMigratesToSystemWithoutChangingOtherPreferences() async throws {
        let (model,defaults,_) = await fixture()
        defaults.set("Silver Aerogel — Opaque",forKey:"appearance")
        defaults.set(CursorShape.underline.rawValue,forKey:"cursorShape")
        defaults.set(EditorFontChoice.sourceCodePro.rawValue,forKey:"editorFont")
        AppPreferences.registerDefaults(in:defaults)
        XCTAssertEqual(defaults.string(forKey:"appearance"),"System")
        XCTAssertEqual(ColorTheme.saved("Silver Aerogel — Opaque"),.system)
        XCTAssertFalse(ColorTheme.allCases.contains{$0.rawValue.contains("Silver")})
        XCTAssertEqual(defaults.string(forKey:"cursorShape"),"Underline")
        XCTAssertEqual(defaults.string(forKey:"editorFont"),EditorFontChoice.sourceCodePro.rawValue)
        _ = await model.flush()
    }
    func testOriginalSurfacesAndSyntaxAreUnchangedAndPresetRolesHaveContrast() throws {
        for theme in [ColorTheme.system, .light, .dark] {
            let c = WorkspaceColors(theme: theme)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                for (actual, baseline) in [(c.editor, WorkspacePalette.editor), (c.sidebar, WorkspacePalette.sidebar), (c.quickAccess, WorkspacePalette.quickAccess), (c.status, WorkspacePalette.toolbar), (c.active, WorkspacePalette.selection), (c.pinSelection, WorkspacePalette.pinSelection), (c.separator, WorkspacePalette.separator), (c.text, .textColor), (c.textSelection, .selectedTextBackgroundColor), (c.selectedText, .selectedTextColor), (c.cursor, .textInsertionPointColor)] {
                    XCTAssertEqual(try resolved(actual, appearance), try resolved(baseline, appearance))
                }
                for kind in [SyntaxToken.Kind.string, .code, .comment, .keyword, .number, .heading, .link] {
                    XCTAssertEqual(try resolved(c.syntax(kind), appearance), try resolved(NativeEditor.Coordinator.color(kind), appearance))
                }
            }
        }
        let expected: [UInt32] = [0xDFDBC3, 0xFEF49C, 0x000000, 0x000000, 0x2B66C9, 0x8E3527, 0x13773D]
        for (index, theme) in ColorTheme.allCases.filter(\.isImported).enumerated() {
            let p = try XCTUnwrap(theme.palette), c = WorkspaceColors(theme: theme)
            let appearance: NSAppearance.Name = theme.darkAppearance == true ? .darkAqua : .aqua
            XCTAssertEqual(try resolved(c.editor, appearance), ThemeRGB(expected[index]).color)
            for surface in [c.editor, c.sidebar, c.quickAccess, c.status, c.active, c.pinSelection, c.textSelection] { XCTAssertEqual(surface.alphaComponent, 1) }
            XCTAssertGreaterThanOrEqual(ratio(c.text, c.editor), 4.5)
            XCTAssertGreaterThanOrEqual(ratio(c.selectedText, c.textSelection), 4.5)
            XCTAssertGreaterThanOrEqual(ratio(c.cursor, c.editor), 3)
            let findFill = try XCTUnwrap(c.findFill)
            XCTAssertGreaterThanOrEqual(ratio(c.text, findFill), 4.5)
            for kind in [SyntaxToken.Kind.string, .code, .comment, .keyword, .number, .heading, .link] { XCTAssertGreaterThanOrEqual(ratio(c.syntax(kind), c.editor), 4.5) }
            for surface in [p.chrome, p.sidebar, p.quickAccess, p.active] { XCTAssertGreaterThanOrEqual(p.foreground.readable(on: surface).contrast(on: surface), 4.5) }
        }
    }
    func testIncreaseContrastUsesNeutralNativeRolesWithoutChangingSavedTheme() async throws {
        let (model, defaults, _) = await fixture()
        for theme in ColorTheme.allCases.filter(\.isImported) {
            defaults.set(theme.rawValue, forKey: "appearance")
            let c = WorkspaceColors(theme: theme, highContrast: true)
            XCTAssertFalse(c.usesPreset)
            let appearance: NSAppearance.Name = theme.darkAppearance == true ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua
            XCTAssertEqual(try resolved(c.editor, appearance), try resolved(WorkspacePalette.editor, appearance))
            XCTAssertGreaterThanOrEqual(ratio(try resolved(c.text, appearance), try resolved(c.editor, appearance)), 4.5)
            for kind in [SyntaxToken.Kind.string, .comment, .number, .keyword, .link] { XCTAssertEqual(try resolved(c.syntax(kind), appearance), try resolved(.textColor, appearance)) }
            XCTAssertEqual(defaults.string(forKey: "appearance"), theme.rawValue)
            XCTAssertTrue(WorkspaceColors(theme: theme).usesPreset)
        }
        _ = await model.flush()
    }
    func testLivePresetSwitchRetainsSourceSelectionUndoAndSyntaxAfterRerender() async throws {
        let (model, _, _) = await fixture(), coordinator = NativeEditor.Coordinator(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 450), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        let container = try XCTUnwrap(window.contentView), id = try XCTUnwrap(model.selectedID)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        let text = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        let original = text.string, neutralSelection = text.selectedTextAttributes
        text.insertText("// Typed\n", replacementRange: NSRange(location: (original as NSString).length, length: 0))
        text.setSelectedRange(NSRange(location: 2, length: 3))
        for theme in ColorTheme.allCases + [.system, .light, .dark] {
            window.appearance = theme.nativeAppearance
            let config = EditorConfiguration(theme: theme)
            coordinator.render(try XCTUnwrap(model.current), in: container, configuration: config)
            await coordinator.pending[id]?.value
            XCTAssertTrue(model.editorSessions.scrollViews[id]?.documentView === text)
            XCTAssertEqual(text.string, original + "// Typed\n"); XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 3))
            XCTAssertTrue(text.undoManager?.canUndo == true)
            let c = WorkspaceColors(theme: theme)
            XCTAssertEqual(text.backgroundColor, c.editor); XCTAssertEqual(text.cursorColor, c.cursor)
            if theme.isImported { XCTAssertEqual(text.selectedTextAttributes[.foregroundColor] as? NSColor, c.selectedText) }
            else { XCTAssertTrue(NSDictionary(dictionary: text.selectedTextAttributes).isEqual(to: neutralSelection)) }
            let storage = try XCTUnwrap(text.textStorage)
            let keyword = (text.string as NSString).range(of: "struct")
            XCTAssertEqual(storage.attribute(.foregroundColor, at: keyword.location, effectiveRange: nil) as? NSColor, c.syntax(.keyword), theme.rawValue)
            // An ordinary SwiftUI rerender must not erase syntax or reset the source/Undo.
            coordinator.render(try XCTUnwrap(model.current), in: container, configuration: config)
            XCTAssertEqual(storage.attribute(.foregroundColor, at: keyword.location, effectiveRange: nil) as? NSColor, c.syntax(.keyword), theme.rawValue)
        }
        text.undoManager?.undo(); XCTAssertEqual(text.string, original); XCTAssertEqual(model.current?.text, original)
        _ = await model.flush()
    }
    func testPresetSwitchRestylesAlreadyColoredLargeBuffer() async throws {
        let (model, _, _) = await fixture(), coordinator = NativeEditor.Coordinator(model: model)
        model.create(title: "Large", text: String(repeating: "note\n", count: 50_001))
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 450))
        for theme in [ColorTheme.homebrew, .novel, .pro] {
            coordinator.render(try XCTUnwrap(model.current), in: container, configuration: EditorConfiguration(theme: theme))
            await coordinator.pending[model.selectedID!]?.value
            let text = try XCTUnwrap(model.editorSessions.scrollViews[model.selectedID!]?.documentView as? PlainTextView)
            XCTAssertEqual(text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, WorkspaceColors(theme: theme).text)
        }
        _ = await model.flush()
    }
    func testNativeNormalAndMinimumPresetWindowsHaveNeutralTitleBars() async throws {
        let (model, defaults, _) = await fixture()
        let active = model.selectedID!
        model.create(title: "Notes", text: "A quiet place for ideas.\nEverything stays in a buffer.")
        model.create(title: "Config.json", text: "{\"example\":true}", language: .json)
        model.select(active)
        for theme in ColorTheme.allCases.filter(\.isImported) {
            defaults.set(theme.rawValue, forKey: "appearance")
            for (width, height, size) in [(1180.0, 760.0, "normal"), (700.0, 450.0, "minimum")] {
                let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
                let window = NSWindow(contentViewController: host)
                window.styleMask = [.titled, .closable, .miniaturizable, .resizable]; window.isReleasedWhenClosed = false
                window.title = AppIdentity.displayName; window.appearance = theme.nativeAppearance
                window.setContentSize(NSSize(width: width, height: height)); WorkspaceWindowAppearance.apply(to: window)
                host.view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(210))
                let appearance: NSAppearance.Name = theme.darkAppearance == true ? .darkAqua : .aqua
                XCTAssertEqual(try resolved(window.backgroundColor, appearance), try resolved(WorkspacePalette.toolbar, appearance))
                XCTAssertNotEqual(try resolved(window.backgroundColor, appearance), try resolved(WorkspaceColors(theme: theme).editor, appearance))
                XCTAssertNotNil(window.toolbar); XCTAssertTrue(window.titlebarAppearsTransparent)
                XCTAssertEqual(host.view.bounds.size.width, width, accuracy: 1); XCTAssertEqual(host.view.bounds.size.height, height, accuracy: 1)
                try export(window.contentView?.superview ?? host.view, "theme-\(theme.id)-\(size)")
                window.close()
            }
        }
        model.mutate(active) {
            $0.language = .markdown
            $0.messages = [ChatMessage(role: "assistant", text: "## A small next step\n\nKeep the useful details close.\n\n> Give unfinished thoughts some room.\n\n- Review the draft\n- Save the result", provider: .openAI, model: "Synthetic preview")]
        }
        model.textChanged(active, text: "# Working notes\n\nA quiet place for ideas.\n\n> Keep the next useful detail.\n\n- Review the draft\n- Save a few links\n\n[Reference](https://example.com)\n\n```swift\nlet count = 3\n```")
        model.provider = .openAI; model.showAI = true; model.showPreview = true
        for theme in [ColorTheme.novel, .ocean, .redSands] {
            defaults.set(theme.rawValue, forKey: "appearance")
            let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
            let window = NSWindow(contentViewController: host); window.isReleasedWhenClosed = false
            window.title = AppIdentity.displayName
            window.setContentSize(NSSize(width: 1180, height: 760)); window.appearance = theme.nativeAppearance
            WorkspaceWindowAppearance.apply(to: window); host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(230))
            let editor = try XCTUnwrap(model.editorSessions.scrollViews[active]?.documentView as? PlainTextView)
            XCTAssertEqual(editor.string, model.current?.text)
            try export(window.contentView?.superview ?? host.view, "theme-panels-\(theme.rawValue)")
            window.close()
        }
        model.showAI = false; model.showPreview = false
        // Retained longest menu label fits the existing integrated Settings layout.
        defaults.set(ColorTheme.redSands.rawValue, forKey: "appearance"); model.openSettings(.appearance)
        let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
        let window = NSWindow(contentViewController: host); window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 700, height: 450)); window.appearance = NSAppearance(named: .aqua)
        host.view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(150))
        try export(host.view, "theme-red-sands-settings-minimum"); window.close()
        _ = await model.flush()
    }
    func testSavedThemeAppliesThroughSettingsBackToScrolledCachedEditors() async throws {
        let (model, defaults, _) = await fixture()
        let id = try XCTUnwrap(model.selectedID), source = String(repeating: model.current!.text, count: 40)
        model.textChanged(id, text: source)
        let host = NSHostingView(rootView: MainView(model: model).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host; defer { window.close() }
        host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(250))
        let scroll = try XCTUnwrap(model.editorSessions.scrollViews[id]), text = try XCTUnwrap(scroll.documentView as? PlainTextView)
        text.insertText("// typed\n", replacementRange: NSRange(location: source.utf16.count, length: 0))
        text.breakUndoCoalescing(); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(230))
        text.setSelectedRange(NSRange(location: 2, length: 3)); model.aiPrompt = "Retained draft"
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 300)); scroll.reflectScrolledClipView(scroll.contentView)
        let position = scroll.contentView.bounds.origin
        XCTAssertGreaterThan(position.y, 0)
        for theme in ColorTheme.allCases.filter(\.isImported) {
            model.openSettings(.appearance); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(60))
            defaults.set(theme.rawValue, forKey: "appearance")
            model.closeSettings(); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(230))
            XCTAssertTrue(model.editorSessions.scrollViews[id]?.documentView === text)
            XCTAssertEqual(text.backgroundColor, WorkspaceColors(theme: theme).editor)
            XCTAssertEqual(text.string, source + "// typed\n"); XCTAssertEqual(text.selectedRange(), NSRange(location: 2, length: 3))
            XCTAssertEqual(scroll.contentView.bounds.origin, position, "theme=\(theme.rawValue), saved=\(model.editorSessions.positions[id] as Any)"); XCTAssertEqual(model.aiPrompt, "Retained draft")
            XCTAssertTrue(text.undoManager?.canUndo == true)
        }
        text.undoManager?.undo(); XCTAssertEqual(model.current?.text, source)
        _ = await model.flush()
    }
    private func export(_ view: NSView, _ name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] else { return }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
    }
}
