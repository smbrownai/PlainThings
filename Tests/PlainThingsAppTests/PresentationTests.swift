import XCTest
import AppKit
import SwiftUI
import PlainThingsCore
@testable import PlainThings

@MainActor final class PresentationTests: XCTestCase {
    func testKeyStatusInAppKitWithoutAnActiveSwiftUIScene() async throws {
        _ = NSApplication.shared
        let status = AssistantModelStatus(provider: .gemini, model: "Test", containsKey: { credential in
            credential == .gemini
        })
        let host = NSHostingController(rootView: status.environment(\.scenePhase, .inactive).fixedSize())
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        host.view.layoutSubtreeIfNeeded()
        let expected = NSHostingView(rootView: Text("Test").textSelection(.enabled).fixedSize()).fittingSize.width
        XCTAssertGreaterThan(expected, 0)
        for _ in 0..<100 {
            if abs(host.view.fittingSize.width - expected) < 1 { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(host.view.fittingSize.width, expected, accuracy: 1)
    }

    private func model() async throws -> AppModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsPresentation-\(UUID())")
        let suite = "PlainThingsPresentation.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: root); UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let model = AppModel(root: root, defaults: defaults); await model.load(); return model
    }
    private func export<V: View>(_ view: V, name: String) throws -> NSImage {
        let renderer = ImageRenderer(content: view); renderer.scale = 2
        let image = try XCTUnwrap(renderer.nsImage)
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            let directory = URL(fileURLWithPath: output); try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + ".png"))
        }
        return image
    }
    func testAssistantMarkdownRendersAndWrapsFullHeightAtChatWidth() throws {
        _ = NSApplication.shared
        let source = """
        This summarizes a **sample professional bio**, a template someone might use as a starting point.

        - **Who:** Maya Torres, a fictional UX designer based in Portland.
        - **Experience:** More than eight years focused on healthcare and education.
        - **Approach:** Simple, human-centered design and collaboration with engineers.

        1. First step
        2. Second step

        ```swift
        let example = "literal"
        ```

        ![image stays literal](https://example.com/image.png)
        """
        let inline = MarkdownDocument.inlineText("**Who:** Maya")
        XCTAssertEqual(String(inline.characters), "Who: Maya")
        XCTAssertTrue(inline.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        let dark = try export(ChatMessageContent(text: source).padding(12).frame(width: 285).background(Color(nsColor: .textBackgroundColor)).environment(\.colorScheme, .dark), name: "chat-dark")
        let light = try export(ChatMessageContent(text: source).padding(12).frame(width: 285).background(Color(nsColor: .textBackgroundColor)).environment(\.colorScheme, .light), name: "chat-light")
        XCTAssertEqual(dark.size.width, 285); XCTAssertGreaterThan(dark.size.height, 300)
        XCTAssertEqual(light.size, dark.size)
        let wider = try export(ChatMessageContent(text: source).padding(12).frame(width: 500), name: "chat-wide")
        XCTAssertLessThan(wider.size.height, dark.size.height)
    }
    func testDedicatedQuickAccessBarHasBoundedHeightInBothThemes() async throws {
        let model = try await model()
        model.create(title: "AI Usage"); model.create(title: "Another buffer")
        for (scheme, name) in [(ColorScheme.dark, "quick-access-dark"), (.light, "quick-access-light")] {
            let host = NSHostingView(rootView: QuickAccessBar(model: model).environment(\.colorScheme, scheme))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 36), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 700, height: 36)
            host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(host.fittingSize.height, 36)
            if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
        }
        _ = await model.flush()
    }
    func testEmptyQuickAccessBarKeepsActiveUnpinnedBufferInBothThemes() async throws {
        let model = try await model(); let active = try XCTUnwrap(model.selectedID)
        model.unpin(active)
        for (scheme, name) in [(ColorScheme.dark, "quick-access-empty-dark"), (.light, "quick-access-empty-light")] {
            let host = NSHostingView(rootView: QuickAccessBar(model: model).environment(\.colorScheme, scheme))
            host.frame = NSRect(x: 0, y: 0, width: 700, height: 36)
            host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(host.fittingSize.height, 36)
            XCTAssertEqual(model.current?.id, active); XCTAssertTrue(model.pinnedIDs.isEmpty)
            if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"],
               let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
            }
        }
        _ = await model.flush()
    }
    func testFindMatchFeedbackSurvivesFocusStylingAndResizing() async throws {
        let model = try await model(); let id = try XCTUnwrap(model.selectedID)
        model.textChanged(id, text: "A fictional bio with 🌍 and another fictional sentence.")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let coordinator = NativeEditor.Coordinator(model: model)
        coordinator.render(try XCTUnwrap(model.current), in: try XCTUnwrap(window.contentView))
        let text = try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        window.makeFirstResponder(text)
        let pasteboard = try FindFixture.board()
        defer { pasteboard.clearContents() }
        pasteboard.clearContents(); pasteboard.setString("fictional", forType: .string)
        text.editorFind.perform(.showFindInterface)
        let bar = try XCTUnwrap(text.enclosingScrollView?.findBarView)
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let field = try XCTUnwrap(fields(bar).first { $0.isEditable })
        window.makeFirstResponder(field)
        let input = try XCTUnwrap(window.firstResponder as? NSTextView)
        input.insertText("fictional", replacementRange: NSRange(location: 0, length: (input.string as NSString).length))
        text.editorFind.perform(.nextMatch)
        // This offscreen run does not produce incremental match ranges.
        // Exercise navigation feedback using the same background renderer and geometry.
        for _ in 0..<100 where text.editorFind.highlightedRanges.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(text.editorFind.highlightedRanges.count, 1)
        XCTAssertTrue(text.editorFind.highlightedRanges.allSatisfy { (text.string as NSString).substring(with: $0) == "fictional" })
        XCTAssertFalse(text.editorFind.highlightRects.isEmpty)
        window.makeFirstResponder(field)
        coordinator.render(try XCTUnwrap(model.current), in: try XCTUnwrap(window.contentView))
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(text.editorFind.highlightedRanges.count, 1)
        text.setFrameSize(NSSize(width: 350, height: 300))
        XCTAssertTrue(text.editorFind.highlightRects.allSatisfy { $0.width > 0 && $0.height > 0 })
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            text.appearance = NSAppearance(named: .darkAqua)
            if let bitmap = text.bitmapImageRepForCachingDisplay(in: text.bounds) {
                text.cacheDisplay(in: text.bounds, to: bitmap)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: output).appendingPathComponent("find-highlight.png"))
            }
        }
        XCTAssertEqual(model.current?.text, "A fictional bio with 🌍 and another fictional sentence.")
        text.editorFind.perform(.hideFindInterface); XCTAssertTrue(text.editorFind.highlightedRanges.isEmpty)
        _ = await model.flush()
    }
}
