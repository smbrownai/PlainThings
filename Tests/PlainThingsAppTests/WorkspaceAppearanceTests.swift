import XCTest
import AppKit
import SwiftUI
import PlainThingsCore
import UniformTypeIdentifiers
@testable import PlainThings

@MainActor final class WorkspaceAppearanceTests: XCTestCase {
    private func resolved(_ color: NSColor, appearance: NSAppearance.Name) throws -> NSColor {
        var value: NSColor?
        try XCTUnwrap(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
            value = color.usingColorSpace(.sRGB)
        }
        return try XCTUnwrap(value)
    }
    private func fixture() async -> (AppModel, UserDefaults) {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsAppearance-\(UUID())")
        let suite = "PlainThingsAppearance.\(UUID())"
        // Each test has its own persistent domain; no real application preferences are touched.
        let isolated = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); isolated.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: isolated); await model.load()
        model.create(title: "Workspace notes", text: "# Workspace notes\n\nA quiet place for ideas, drafts, and things to keep close.\n\n## Today\n- Write down the next useful idea.\n- Keep working buffers pinned.\n\n## Next\nReview the release checklist, then turn these notes into a short plan.", language: .markdown)
        let active = model.selectedID!
        model.create(title: "Release checklist", text: "Review and verify.", language: .markdown)
        model.create(title: "Meeting notes", text: "Synthetic notes only.")
        model.create(title: "JSON sample", text: "{\"example\":true}", language: .json)
        model.create(title: "Shell snippets", text: "echo hello", language: .shell)
        model.select(active); _ = await model.flush()
        return (model, isolated)
    }
    func testGroupedSidebarKeepsScrollExtentWhileScrolling() async throws {
        let (model, defaults) = await fixture()
        defaults.set(true, forKey: "groupBuffersByHashtag")
        for index in 0..<35 {
            model.create(title: "Sample \(index)")
            let id = try XCTUnwrap(model.selectedID)
            model.mutate(id) { $0.setHashtags(index < 12 ? ["tag-\(index)"] : ["large"]) }
        }
        _ = await model.flush()
        let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
        let window = WorkspaceWindowAppearance.makeWindow(contentViewController: host)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1100, height: 700))
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        func sidebar(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.bounds.width < 220,
               scroll.bounds.height > 200, (scroll.documentView?.bounds.height ?? 0) > scroll.bounds.height {
                return scroll
            }
            for child in view.subviews {
                if let found = sidebar(in: child) { return found }
            }
            return nil
        }
        let scroll = try XCTUnwrap(sidebar(in: host.view))
        let document = try XCTUnwrap(scroll.documentView)
        let height = document.bounds.height
        for fraction in [0.5, 1.0, 0.0] {
            let y = (height - scroll.contentView.bounds.height) * fraction
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(scroll.contentView.bounds.minY, y, accuracy: 2)
            XCTAssertEqual(document.bounds.height, height, accuracy: 1)
        }
    }

    func testAdaptiveSurfacesStayOpaqueDistinctAndReadable() throws {
        let colors = [WorkspacePalette.editor, WorkspacePalette.toolbar, WorkspacePalette.sidebar, WorkspacePalette.quickAccess, WorkspacePalette.selection, WorkspacePalette.separator]
        for color in colors {
            let light = try resolved(color, appearance: .aqua), dark = try resolved(color, appearance: .darkAqua)
            XCTAssertEqual(light.alphaComponent, 1); XCTAssertEqual(dark.alphaComponent, 1)
            XCTAssertGreaterThan(light.redComponent, dark.redComponent)
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let editor = try resolved(WorkspacePalette.editor, appearance: appearance)
            let sidebar = try resolved(WorkspacePalette.sidebar, appearance: appearance)
            let toolbar = try resolved(WorkspacePalette.toolbar, appearance: appearance)
            XCTAssertNotEqual(editor, sidebar); XCTAssertNotEqual(editor, toolbar)
        }
        for appearance in [NSAppearance.Name.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let ink = try resolved(.labelColor, appearance: appearance)
            for surface in [WorkspacePalette.editor, WorkspacePalette.sidebar, WorkspacePalette.toolbar] {
                XCTAssertGreaterThan(contrastRatio(ink, try resolved(surface, appearance: appearance)), 4.5)
            }
            XCTAssertGreaterThan(contrastRatio(try resolved(.alternateSelectedControlTextColor, appearance: appearance), try resolved(.selectedContentBackgroundColor, appearance: appearance)), 4.5)
        }
    }
    private func contrastRatio(_ a: NSColor, _ b: NSColor) -> CGFloat {
        func luminance(_ color: NSColor) -> CGFloat {
            func channel(_ value: CGFloat) -> CGFloat { let value = min(1, max(0, value)); return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(color.redComponent) + 0.7152 * channel(color.greenComponent) + 0.0722 * channel(color.blueComponent)
        }
        let x = luminance(a), y = luminance(b)
        return (max(x,y) + 0.05) / (min(x,y) + 0.05)
    }

    func testDisplayNameKeepsExecutableBundleAndTransferIdentities() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(AppIdentity.displayName, "Plain Things")
        XCTAssertEqual(info["CFBundleName"] as? String, "Plain Things")
        XCTAssertEqual(info["CFBundleDisplayName"] as? String, "Plain Things")
        XCTAssertEqual(info["CFBundleExecutable"] as? String, "PlainThings")
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, "com.plainthings.mac")
        XCTAssertEqual(UTType.quickAccessBuffer.identifier, "com.plainthings.mac.quick-access-buffer")
        XCTAssertEqual(Credential.allCases.map(\.rawValue), ["openAI", "claude", "gemini", "grok", "githubRepository", "githubGist"])
    }
    func testWorkspaceNormalAndMinimumLayoutsBothThemesAndCenteredRecentlyDeleted() async throws {
        let (model, defaults) = await fixture()
        for (appearance, name) in [("Light", "light"), ("Dark", "dark")] {
            defaults.set(appearance, forKey: "appearance")
            for (width, height, sizeName) in [(1180.0, 760.0, "normal"), (700.0, 450.0, "minimum")] {
                let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
                let window = WorkspaceWindowAppearance.makeWindow(contentViewController: host)
                window.setContentSize(NSSize(width: width, height: height))
                window.appearance = NSAppearance(named: appearance == "Dark" ? .darkAqua : .aqua)
                host.view.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(180))
                XCTAssertEqual(host.view.bounds.width, width, accuracy: 1)
                XCTAssertEqual(host.view.bounds.height, height, accuracy: 1)
                XCTAssertTrue(window.title.isEmpty)
                XCTAssertEqual(window.titleVisibility, .hidden)
                let bitmap = try XCTUnwrap(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
                host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
                try verifyRecentlyDeletedCenter(bitmap, width: width, height: height, dark: appearance == "Dark")
                XCTAssertNotNil(window.toolbar)
                XCTAssertTrue(window.titlebarAppearsTransparent)
                XCTAssertEqual(try resolved(window.backgroundColor, appearance: appearance == "Dark" ? .darkAqua : .aqua), try resolved(WorkspacePalette.toolbar, appearance: appearance == "Dark" ? .darkAqua : .aqua))
                if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent("workspace-\(name)-\(sizeName).png"))
                    if let frame = window.contentView?.superview, let full = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                        frame.cacheDisplay(in: frame.bounds, to: full)
                        try XCTUnwrap(full.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent("window-\(name)-\(sizeName).png"))
                    }
                }
                window.close()
            }
        }
        _ = await model.flush()
    }
    private func verifyRecentlyDeletedCenter(_ bitmap: NSBitmapImageRep, width: Double, height: Double, dark: Bool) throws {
        let sx = Double(bitmap.pixelsWide) / width, sy = Double(bitmap.pixelsHigh) / height
        let background = try resolved(WorkspacePalette.sidebar, appearance: dark ? .darkAqua : .aqua)
        var left = bitmap.pixelsWide, right = -1
        // Isolate the sidebar footer label, above the global status bar and below the scrolling list.
        for y in Int((height - 70) * sy)..<Int((height - 35) * sy) {
            for x in Int(14 * sx)..<Int(202 * sx) {
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), abs(c.redComponent - background.redComponent) > 0.2 {
                    left = min(left, x); right = max(right, x)
                }
            }
        }
        XCTAssertGreaterThan(right, left, "Recently Deleted must remain visible")
        XCTAssertEqual(Double(left + right) / (2 * sx), 107.5, accuracy: 4, "Recently Deleted artwork/text must stay centered in the 215-point sidebar")
    }
    func testLineNumberIndexUpdatesAtUnicodeBoundaries() {
        var index = LineIndex()
        let value = NSMutableString(string: "")
        func replace(_ range: NSRange, _ new: String, _ expected: [Int]) {
            value.replaceCharacters(in: range, with: new)
            let length = new.utf16.count
            index.update(value, range: NSRange(location: range.location, length: length), delta: length - range.length)
            XCTAssertEqual(index.starts, expected)
        }
        replace(NSRange(location: 0, length: 0), "😊\r\nβ\n\u{2028}x", [0, 4, 6, 7])
        replace(NSRange(location: 3, length: 0), "x", [0, 3, 5, 7, 8])
        replace(NSRange(location: 3, length: 1), "", [0, 4, 6, 7])
        replace(NSRange(location: 0, length: 8), "", [0])
    }

    func testScrolledBufferClipsLineNumbersWithAndWithoutFind() async throws {
        let (model, defaults) = await fixture()
        model.create(title: "Scrolling", text: String(repeating: "Searchable line\n", count: 120))
        defaults.set(true, forKey: "showLineNumbers")
        defaults.set(true, forKey: "showSidebar")
        let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
        let window = WorkspaceWindowAppearance.makeWindow(contentViewController: host)
        defer { window.close() }
        window.setContentSize(NSSize(width: 900, height: 640))
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        let scroll = try XCTUnwrap(model.editorSessions.scrollViews[try XCTUnwrap(model.selectedID)])
        let view = try XCTUnwrap(scroll.documentView as? PlainTextView)
        let numbers = try XCTUnwrap(scroll.numbers)
        let originalFrame = scroll.contentView.frame
        for action in [NSTextFinder.Action.showFindInterface, .showReplaceInterface, .hideFindInterface] {
            let showFind = action != .hideFindInterface
            XCTAssertTrue(EditorCommands.find(action, target: view))
            try await Task.sleep(for: .milliseconds(350))
            host.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(scroll.isFindBarVisible, showFind)
            if showFind {
                let bar = try XCTUnwrap(scroll.findBarView)
                let bottom = bar.convert(bar.bounds, to: scroll).maxY
                XCTAssertEqual(scroll.contentView.frame.minY, bottom, accuracy: 0.5)
                XCTAssertEqual(numbers.frame.minY, bottom, accuracy: 0.5)
                scroll.tile()
                XCTAssertEqual(scroll.contentView.frame.minY, bottom, accuracy: 0.5)
                XCTAssertEqual(scroll.contentView.frame.maxY, originalFrame.maxY, accuracy: 0.5)
            }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 187))
            scroll.reflectScrolledClipView(scroll.contentView)
            XCTAssertGreaterThan(try XCTUnwrap(numbers.visibleRows().first).number, 1)
            let gutter = numbers.convert(numbers.bounds, to: scroll)
            XCTAssertEqual(gutter.minY, scroll.contentView.frame.minY, accuracy: 0.5)
            XCTAssertEqual(gutter.maxY, scroll.contentView.frame.maxY, accuracy: 0.5)
            if showFind {
                let bar = try XCTUnwrap(scroll.findBarView)
                XCTAssertFalse(gutter.intersects(bar.convert(bar.bounds, to: scroll)))
            } else {
                XCTAssertEqual(scroll.contentView.frame, originalFrame)
            }
            XCTAssertTrue(scroll.contentView.clipsToBounds)
            XCTAssertTrue(numbers.clipsToBounds)
        }
    }

    func testLineNumbersTrackLayoutAndSelection() async throws {
        let (model, defaults) = await fixture()
        let source = String(repeating: "wrapped text ", count: 14) + "\n\nthree\n"
        model.create(title: "Numbers", text: source)
        defaults.set(true, forKey: "showLineNumbers")
        let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
        let window = WorkspaceWindowAppearance.makeWindow(contentViewController: host)
        defer { window.close() }
        window.setContentSize(NSSize(width: 900, height: 640))
        host.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(180))
        host.view.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(model.editorSessions.scrollViews[try XCTUnwrap(model.selectedID)])
        let view = try XCTUnwrap(scroll.documentView as? PlainTextView)
        let numbers = try XCTUnwrap(scroll.numbers)
        XCTAssertGreaterThanOrEqual(view.textContainerInset.width, numbers.gutterWidth)
        view.setSelectedRange(NSRange(location: (source as NSString).length, length: 0))
        let rows = numbers.visibleRows()
        XCTAssertEqual(rows.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(rows.filter(\.current).map(\.number), [4])
        let firstBreak = (source as NSString).range(of: "\n").location
        view.blocks.set([firstBreak, source.utf16.count - 1])
        let storage = try XCTUnwrap(view.textStorage)
        view.blocks.applySpacing(to: storage)
        let spaced = numbers.visibleRows()
        if rows.count == 4, spaced.count == 4 {
            XCTAssertEqual(spaced[2].middle - rows[2].middle, EditorBlocks.gap, accuracy: 1)
        }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(spaced.last).middle - (try XCTUnwrap(rows.last)).middle, EditorBlocks.gap - 1)
        XCTAssertEqual(numbers.visibleRows().map(\.number), [1, 1, 2, 1])
        XCTAssertEqual(numbers.visibleRows().filter(\.current).map(\.number), [1])
        if rows.count == 4 { XCTAssertGreaterThan(rows[1].middle - rows[0].middle, rows[2].middle - rows[1].middle) }
        XCTAssertEqual(view.string, source)
        if let path = ProcessInfo.processInfo.environment["LINE_NUMBER_PREVIEW"],
           let bitmap = scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds) {
            scroll.cacheDisplay(in: scroll.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        view.blocks.set([])
        view.blocks.applySpacing(to: storage)
        view.insertText("last\n", replacementRange: view.selectedRange())
        XCTAssertEqual(numbers.index.starts.count, 5)
        defaults.set(false, forKey: "showLineNumbers")
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertNil(scroll.numbers)
        XCTAssertEqual(view.string, source + "last\n")
    }

    func testEditorWidthFollowsWindowAndScrollBarFollowsPane() async throws {
        let (model, defaults) = await fixture()
        defaults.set(false, forKey: "showSidebar")
        let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
        let window = WorkspaceWindowAppearance.makeWindow(contentViewController: host)
        defer { window.close() }
        window.setContentSize(NSSize(width: 1000, height: 600))
        func layout() async throws {
            host.view.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            host.view.layoutSubtreeIfNeeded()
        }
        try await layout()
        let id = try XCTUnwrap(model.selectedID)
        let scroll = try XCTUnwrap(model.editorSessions.scrollViews[id])
        let text = try XCTUnwrap(scroll.documentView as? PlainTextView)
        let original = text.string
        let range = NSRange(location: 2, length: 5)
        text.setSelectedRange(range)
        let normal = text.textContainerInset.width + (try XCTUnwrap(text.textContainer)).lineFragmentPadding
        XCTAssertEqual(scroll.frame.width, 1000, accuracy: 1)
        XCTAssertEqual(EditorWidth(rawValue: "All")?.label, "Full")
        scroll.scrollerStyle = .legacy
        for (choice, fraction) in [(EditorWidth.threeQuarters, 0.75), (.half, 0.5), (.full, 1.0)] {
            model.openSettings(.appearance)
            try await layout()
            defaults.set(choice.rawValue, forKey: EditorWidth.preferenceKey)
            model.closeSettings()
            for (width, sidebar) in [(1400.0, false), (1400.0, true), (760.0, true), (760.0, false)] {
                defaults.set(sidebar, forKey: "showSidebar")
                window.setContentSize(NSSize(width: width, height: 600))
                try await layout()
                let bar = try XCTUnwrap(scroll.verticalScroller)
                let edge = bar.convert(bar.bounds, to: host.view).maxX
                XCTAssertEqual(edge, width, accuracy: 1, "\(choice) sidebar=\(sidebar)")
                XCTAssertEqual(scroll.frame.width, width - (sidebar ? 216 : 0), accuracy: 1)
                let available = scroll.bounds.width - bar.frame.width
                let expected = min(available - 2 * normal, width * fraction)
                XCTAssertEqual(scroll.contentSize.width, available, accuracy: 1)
                XCTAssertEqual(scroll.contentView.frame.midX, available / 2, accuracy: 1)
                let container = try XCTUnwrap(text.textContainer)
                XCTAssertEqual(container.containerSize.width - 2 * container.lineFragmentPadding, expected, accuracy: 2)
                XCTAssertEqual(text.selectedRange(), range)
                XCTAssertEqual(text.string, original)
            }
        }
        _ = await model.flush()
    }

    func testCompactTitleBarRemainsStationaryInSettings() async throws {
        let (model, defaults) = await fixture()
        for width in [700.0, 1180.0] {
            let host = NSHostingController(rootView: MainView(model: model).defaultAppStorage(defaults))
            let window = WorkspaceWindowAppearance.makeWindow(contentViewController: host)
            window.setContentSize(NSSize(width: width, height: 600))
            defer { window.close() }

            func geometry(_ state: String) async throws -> [NSRect] {
                try await Task.sleep(for: .milliseconds(200))
                host.view.layoutSubtreeIfNeeded()
                let toolbar = try XCTUnwrap(window.toolbar)
                XCTAssertTrue(toolbar.isVisible)
                XCTAssertEqual(window.toolbarStyle, .unifiedCompact)
                let buttons = try [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].map {
                    let button = try XCTUnwrap(window.standardWindowButton($0))
                    return button.convert(button.bounds, to: nil)
                }
                if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"],
                   let frame = window.contentView?.superview {
                    let bar = NSRect(x: 0, y: frame.bounds.maxY - 70, width: width, height: 70)
                    let image = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: bar))
                    frame.cacheDisplay(in: bar, to: image)
                    try XCTUnwrap(image.representation(using: .png, properties: [:])).write(
                        to: URL(fileURLWithPath: output).appendingPathComponent("toolbar-\(Int(width))-\(state).png"))
                }
                return [window.frame, window.contentLayoutRect] + buttons
            }

            let workspace = try await geometry("workspace")
            model.openSettings(.general)
            XCTAssertTrue(model.showSettings)
            let settings = try await geometry("settings")
            XCTAssertEqual(settings, workspace)
            model.closeSettings()
            let restored = try await geometry("restored")
            XCTAssertEqual(restored, workspace)
        }
        _ = await model.flush()
    }

    func testEffectiveAppearanceSwitchKeepsEditorSelectionAndUndo() async throws {
        let (model, _) = await fixture(), coordinator = NativeEditor.Coordinator(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 450), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; defer { window.close() }
        let container = try XCTUnwrap(window.contentView), id = try XCTUnwrap(model.selectedID)
        coordinator.render(try XCTUnwrap(model.current), in: container)
        let editor = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        let original = editor.string; editor.insertText(" changed", replacementRange: NSRange(location: (original as NSString).length, length: 0))
        editor.setSelectedRange(NSRange(location: 2, length: 3))
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            window.appearance = NSAppearance(named: appearance)
            coordinator.render(try XCTUnwrap(model.current), in: container)
            XCTAssertTrue(model.editorSessions.scrollViews[id]?.documentView === editor)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 3))
            XCTAssertEqual(try resolved(editor.backgroundColor, appearance: appearance), try resolved(WorkspacePalette.editor, appearance: appearance))
            XCTAssertTrue(editor.undoManager?.canUndo == true)
        }
        editor.undoManager?.undo(); XCTAssertEqual(editor.string, original); XCTAssertEqual(model.current?.text, original)
        _ = await model.flush()
    }
}
