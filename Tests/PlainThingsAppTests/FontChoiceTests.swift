import XCTest
import AppKit
import SwiftUI
import CryptoKit
import PlainThingsCore
@testable import PlainThings

@MainActor final class FontChoiceTests: XCTestCase {
    private func fixture() async -> (AppModel, UserDefaults, String) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsFontChoices-\(UUID())")
        let suite = "PlainThingsFontChoices.\(UUID())"
        let isolated = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); isolated.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: isolated); await model.load()
        return (model, isolated, suite)
    }
    func testOptionsDefaultAndSavedChoiceSurviveRegisteringDefaults() async {
        let (model, defaults, suite) = await fixture()
        XCTAssertEqual(EditorFontChoice.choices.prefix(2).map(\.title), ["JetBrains Mono", "Source Code Pro"])
        XCTAssertEqual(EditorFontChoice.saved(nil), .jetBrainsMono)
        XCTAssertEqual(EditorFontChoice.saved("unknown face"), .jetBrainsMono)
        AppPreferences.registerDefaults(in: defaults)
        XCTAssertEqual(defaults.string(forKey: "editorFont"), EditorFontChoice.jetBrainsMono.rawValue)
        defaults.set(EditorFontChoice.sourceCodePro.rawValue, forKey: "editorFont")
        defaults.set(19.0, forKey: "fontSize"); AppPreferences.registerDefaults(in: defaults)
        XCTAssertEqual(UserDefaults(suiteName: suite)?.string(forKey: "editorFont"), EditorFontChoice.sourceCodePro.rawValue)
        XCTAssertEqual(defaults.double(forKey: "fontSize"), 19)
        _ = await model.flush()
    }
    func testBundledSourceCodeProIsUnmodifiedLicensedAndLoadable() throws {
        let url = try XCTUnwrap(EditorFont.resourceURL(for: .sourceCodePro))
        let data = try Data(contentsOf: url)
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), "74bd80d3e42a08517cd7e1108ba3d86f2da29ac0f3065be95e0357956ab9db37")
        let license = try String(contentsOf: url.deletingLastPathComponent().appendingPathComponent("SourceCodePro-OFL.txt"), encoding: .utf8)
        XCTAssertTrue(license.contains("SIL OPEN FONT LICENSE")); XCTAssertTrue(license.contains("Adobe"))
        XCTAssertTrue(EditorFont.isAvailable(.sourceCodePro))
        XCTAssertEqual(EditorFont.font(size: 17, choice: .sourceCodePro).fontName, "SourceCodePro-Regular")
        let choices = EditorFontChoice.choices
        XCTAssertEqual(Set(choices.map(\.title)).count, choices.count)
        let installed = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        for name in installed where !name.hasPrefix(".") {
            guard let family = NSFont(name: name, size: 14)?.familyName, !family.hasPrefix(".") else { continue }
            XCTAssertTrue(choices.contains { $0.title == family }, family)
        }
        for face in choices.dropFirst(2) {
            XCTAssertNil(EditorFont.resourceURL(for: face))
            XCTAssertEqual(EditorFontChoice.saved(face.rawValue), face)
        }
    }
    func testAvailableFacesUseRequestedSizeAndMonospacedAdvances() throws {
        var report: [[String: Any]] = []
        for choice in EditorFontChoice.choices {
            let available = EditorFont.isAvailable(choice)
            let font = EditorFont.font(size: 18, choice: choice)
            XCTAssertEqual(font.pointSize, 18)
            XCTAssertEqual(font.fontName, available ? choice.rawValue : EditorFont.postScriptName)
            let widths = ["iiii", "WWWW", "0000"].map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            XCTAssertEqual(widths[0], widths[1], accuracy: 0.1); XCTAssertEqual(widths[1], widths[2], accuracy: 0.1)
            report.append(["name":choice.title,"available":available,"actualPostScriptName":font.fontName])
        }
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output).appendingPathComponent("font-availability.json"))
        }
    }
    func testMissingFontFallsBackWithoutPretendingRequestedFaceLoaded() {
        let fallback = EditorFont.font(size: 21, choice: .sourceCodePro, lookup: { name, size in
            name == EditorFontChoice.sourceCodePro.rawValue ? nil : NSFont(name: name, size: size)
        })
        XCTAssertEqual(fallback.fontName, "JetBrainsMono-Regular"); XCTAssertEqual(fallback.pointSize, 21)
        let lastResort = EditorFont.font(size: 21, choice: .sourceCodePro, lookup: { _, _ in nil })
        XCTAssertEqual(lastResort.pointSize, 21)
        XCTAssertEqual(lastResort.fontName, NSFont.monospacedSystemFont(ofSize: 21, weight: .regular).fontName)
    }
    func testChangingFontsRestylesSyntaxAndTypingWithoutEditingOrLosingUndoSelectionOrScroll() async throws {
        let (model, _, _) = await fixture(), id = try XCTUnwrap(model.selectedID)
        model.mutate(id) { $0.language = .swift }
        model.textChanged(id, text: "let greeting = \"hello 🌍\"\n" + String(repeating: "// keep source and history\n", count: 150))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 250), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        let container = try XCTUnwrap(window.contentView), coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        try await Task.sleep(for: .milliseconds(180)) // Let mounting/focus and initial layout complete before testing a font change.
        let scroll = try XCTUnwrap(model.editorSessions.scrollViews[id]), text = try XCTUnwrap(scroll.documentView as? PlainTextView)
        text.undoManager?.removeAllActions(); let original = text.string
        text.insertText(" typed", replacementRange: NSRange(location: 0, length: 0)); text.breakUndoCoalescing()
        coordinator.render(try XCTUnwrap(model.current), in: container)
        try await Task.sleep(for: .milliseconds(180))
        text.setSelectedRange(NSRange(location: 6, length: 3)); scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        let position = scroll.contentView.bounds.origin, before = try XCTUnwrap(model.current)
        for choice in EditorFontChoice.choices {
            coordinator.render(try XCTUnwrap(model.current), in: container, configuration: EditorConfiguration(fontChoice: choice))
            try await Task.sleep(for: .milliseconds(180))
            let expected = EditorFont.font(size: 14, choice: choice).fontName
            XCTAssertTrue(model.editorSessions.scrollViews[id]?.documentView === text)
            XCTAssertEqual(text.font?.fontName, expected)
            XCTAssertEqual((text.typingAttributes[.font] as? NSFont)?.fontName, expected)
            XCTAssertEqual((text.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontName, expected)
            XCTAssertEqual(text.selectedRange(), NSRange(location: 6, length: 3))
            XCTAssertEqual(scroll.contentView.bounds.origin, position)
            XCTAssertEqual(model.current, before); XCTAssertTrue(text.undoManager?.canUndo == true)
            let rect = EditorCursorView.drawingRect(for: NSRect(x: 0, y: 0, width: 1, height: 16), shape: .block, font: try XCTUnwrap(text.font))
            XCTAssertGreaterThan(rect.width, 2)
        }
        text.undoManager?.undo(); XCTAssertEqual(text.string, original); XCTAssertEqual(model.current?.text, original)
        _ = await model.flush()
    }
    func testSavedFontChangeAppliesThroughSettingsBackAndRelaunchPreferences() async throws {
        let (model, defaults, _) = await fixture()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        let host = NSHostingView(rootView: MainView(model: model).defaultAppStorage(defaults)); window.contentView = host
        host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(120))
        let id = try XCTUnwrap(model.selectedID), text = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        text.insertText("retained", replacementRange: NSRange(location: 0, length: 0)); text.setSelectedRange(NSRange(location: 1, length: 3))
        model.openSettings(.editor); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(80))
        defaults.set(EditorFontChoice.sourceCodePro.rawValue, forKey: "editorFont")
        model.closeSettings(); host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(220))
        XCTAssertTrue(model.editorSessions.scrollViews[id]?.documentView === text)
        XCTAssertEqual(text.font?.fontName, "SourceCodePro-Regular"); XCTAssertEqual(text.string, "retained")
        XCTAssertEqual(text.selectedRange(), NSRange(location: 1, length: 3)); XCTAssertTrue(text.undoManager?.canUndo == true)
        text.undoManager?.undo(); XCTAssertEqual(model.current?.text, "")
        _ = await model.flush()
    }
    func testFontSettingsPreviewFitsBothThemesAndWindowSizes() async throws {
        let (model, defaults, _) = await fixture()
        model.openSettings(.editor)
        let cases: [(String, String, Double, Double, EditorFontChoice)] = [
            ("Light", "normal", 1180, 760, .jetBrainsMono), ("Dark", "normal", 1180, 760, .sourceCodePro),
            ("Light", "minimum", 700, 450, .jetBrainsMono), ("Dark", "minimum", 700, 450, .sourceCodePro)
        ]
        for (appearance, size, width, height, choice) in cases {
            defaults.set(appearance, forKey: "appearance"); defaults.set(choice.rawValue, forKey: "editorFont")
            let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
            let window = NSWindow(contentViewController: host); window.isReleasedWhenClosed = false
            window.title = AppIdentity.displayName; window.setContentSize(NSSize(width: width, height: height))
            window.appearance = NSAppearance(named: appearance == "Dark" ? .darkAqua : .aqua)
            WorkspaceWindowAppearance.apply(to: window)
            host.view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(host.view.bounds.size, NSSize(width: width, height: height))
            XCTAssertEqual(defaults.string(forKey: "editorFont"), choice.rawValue)
            if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"], let bitmap = host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds) {
                host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent("font-settings-\(appearance.lowercased())-\(size).png"))
            }
            window.close()
        }
        _ = await model.flush()
    }
    func testSettingsFindsEachFontAndLoginAvailabilityGuidance() {
        for query in EditorFontChoice.choices.map(\.title) + ["monospaced", "font family"] { XCTAssertTrue(SettingsPage.editor.matches(query)) }
        for query in ["ChatGPT login", "Claude sign in", "OAuth registration"] { XCTAssertTrue(SettingsPage.connections.matches(query)) }
    }
}
