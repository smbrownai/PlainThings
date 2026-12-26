import XCTest
import AppKit
@testable import PlainThings

@MainActor final class FindRenderingTests: XCTestCase {
    private let source = "this is a test\nI like this a lot."
    private let matches = [NSRange(location: 0, length: 4), NSRange(location: 22, length: 4)]

    private func fixture(dark: Bool) -> (PlainTextView, NSWindow) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { await MainActor.run { window.close() } }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 240))
        let text = PlainTextView(frame: scroll.bounds)
        text.isRichText = false; text.allowsUndo = true; text.usesFindBar = true
        text.isSelectable = true; text.isEditable = true; text.isIncrementalSearchingEnabled = true
        text.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        text.font = EditorFont.font(size: 32)
        text.backgroundColor = dark ? NSColor(calibratedWhite: 0.1, alpha: 1) : .white
        text.textColor = dark ? .white : .black
        text.textContainerInset = NSSize(width: 24, height: 22)
        text.string = source; text.undoManager?.removeAllActions()
        scroll.documentView = text; window.contentView = scroll; window.makeFirstResponder(text)
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        return (text, window)
    }
    private func bitmap(_ text: PlainTextView, draw: () -> Void) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 240, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState(); defer { NSGraphicsContext.restoreGraphicsState() }
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context.cgContext, flipped: true)
        let transform = NSAffineTransform(); transform.translateX(by: 0, yBy: 240); transform.scaleX(by: 1, yBy: -1); transform.concat()
        text.effectiveAppearance.performAsCurrentDrawingAppearance(draw)
        return bitmap
    }
    private func snapshot(_ text: PlainTextView) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(text.bitmapImageRepForCachingDisplay(in: text.bounds))
        text.effectiveAppearance.performAsCurrentDrawingAppearance {
            text.cacheDisplay(in: text.bounds, to: bitmap)
        }
        return bitmap
    }
    private func count(_ bitmap: NSBitmapImageRep, in rect: NSRect? = nil, where predicate: (NSColor) -> Bool) -> Int {
        let scaleX = CGFloat(bitmap.pixelsWide) / bitmap.size.width, scaleY = CGFloat(bitmap.pixelsHigh) / bitmap.size.height
        let rect = rect.map { NSRect(x: $0.minX * scaleX, y: $0.minY * scaleY, width: $0.width * scaleX, height: $0.height * scaleY) }
            ?? NSRect(x: 0, y: 0, width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        var result = 0
        for y in max(0, Int(rect.minY))..<min(bitmap.pixelsHigh, Int(ceil(rect.maxY))) {
            for x in max(0, Int(rect.minX))..<min(bitmap.pixelsWide, Int(ceil(rect.maxX))) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), predicate(color) { result += 1 }
            }
        }
        return result
    }
    private func export(_ bitmap: NSBitmapImageRep, name: String) throws {
        if let output = ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            let url = URL(fileURLWithPath: output).appendingPathComponent(name + ".png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
    }
    func testUnwrappedBlockBackgroundSurvivesHorizontalScrollAndStripRedraws() throws {
        let (text, window) = fixture(dark: false)
        let scroll = try XCTUnwrap(window.contentView as? NSScrollView)
        text.isHorizontallyResizable = true
        let container = try XCTUnwrap(text.textContainer)
        container.widthTracksTextView = false
        container.containerSize.width = .greatestFiniteMagnitude
        text.setFrameSize(NSSize(width: 4000, height: 240))
        let long = String(repeating: "word ", count: 80)
        text.string = long + "\nshort\n" + long
        text.blocks.set([long.utf16.count, long.utf16.count + 6])
        text.blocks.applySpacing(to: try XCTUnwrap(text.textStorage))
        text.dividerColor = .red
        text.layoutManager?.ensureLayout(for: container)

        let reference = try bitmap(text) { text.drawBackground(in: text.visibleRect) }
        // Sample the two dividers and the intervening tint away from the initial margin.
        let rows = (0..<240).filter { y in
            guard let color = reference.colorAt(x: 80, y: y) else { return false }
            return color.redComponent - color.greenComponent > 0.03
        }
        XCTAssertGreaterThan(rows.count, 10)
        scroll.contentView.scroll(to: NSPoint(x: 900, y: 0))
        let visible = text.visibleRect
        XCTAssertGreaterThan(visible.minX, 800)
        let scrolled = try bitmap(text) {
            let shift = NSAffineTransform()
            shift.translateX(by: -visible.minX, yBy: 0)
            shift.concat()
            for x in stride(from: 0, to: Int(visible.width), by: 7) {
                let strip = NSRect(x: visible.minX + CGFloat(x), y: 0, width: 7, height: 240)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: strip).addClip()
                text.drawBackground(in: strip)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        for x in [2, 80, Int(visible.width) - 3] {
            XCTAssertTrue(rows.allSatisfy { reference.colorAt(x: 80, y: $0) == scrolled.colorAt(x: x, y: $0) },
                          "Tint and divider pixels should be continuous at column \(x)")
        }
    }

    func testPersistentFindHighlightsKeepForegroundGlyphsInBothThemes() async throws {
        let pasteboard = try FindFixture.board()
        defer { pasteboard.clearContents() }
        pasteboard.clearContents(); pasteboard.setString("this", forType: .string)
        for dark in [true, false] {
            let (text, window) = fixture(dark: dark); _ = window
            let full = NSRange(location: 0, length: (source as NSString).length)
            let original = try XCTUnwrap(text.textStorage).attributes(at: 0, effectiveRange: nil)
            text.setSelectedRange(matches[0]); text.editorFind.perform(.setSearchString)
            text.setSelectedRange(NSRange(location: full.length, length: 0))
            let baseline = try snapshot(text)
            for (index, match) in matches.enumerated() {
                text.setSelectedRange(NSRange(location: match.location == 0 ? full.length : match.location - 1, length: 0))
                text.editorFind.perform(.nextMatch)
                try await Task.sleep(for: .milliseconds(30))
                XCTAssertEqual(text.selectedRange(), match)
                text.editorFind.finder.cancelFindIndicator()
                // The Find field can own focus: the buffer need not have a selection to keep its feedback.
                text.setSelectedRange(NSRange(location: full.length, length: 0))
                XCTAssertTrue(text.editorFind.highlightedRanges.contains(match))
                let highlighted = try snapshot(text)
                let rect = try XCTUnwrap(text.findRects(for: match).first)
                let foreground: (NSColor) -> Bool = { color in
                    dark ? min(color.redComponent, color.greenComponent, color.blueComponent) > 0.94 : max(color.redComponent, color.greenComponent, color.blueComponent) < 0.06
                }
                let before = count(baseline, in: rect, where: foreground)
                let after = count(highlighted, in: rect, where: foreground)
                XCTAssertGreaterThan(before, 80, "The fixture must contain real glyph pixels")
                XCTAssertGreaterThanOrEqual(after, Int(Double(before) * 0.95), "A highlight must not tint/obscure foreground glyphs")
                XCTAssertGreaterThan(count(highlighted, in: rect) { $0.redComponent > 0.2 && $0.greenComponent > 0.15 && $0.blueComponent < 0.8 * $0.greenComponent }, 50)
                try export(highlighted, name: "find-readable-\(dark ? "dark" : "light")-\(index)")
            }
            XCTAssertEqual(text.string, source)
            XCTAssertTrue(NSDictionary(dictionary: original).isEqual(to: text.textStorage!.attributes(at: 0, effectiveRange: nil)))
            XCTAssertFalse(text.undoManager?.canUndo ?? true)
            text.editorFind.perform(.hideFindInterface); XCTAssertTrue(text.editorFind.highlightedRanges.isEmpty)
        }
    }
    func testFinderClientDrawsOnlyGlyphsWithoutPaintingOverIndicatorBackground() throws {
        let (text, window) = fixture(dark: false); _ = window
        let client = try XCTUnwrap(text.editorFind.finder.client)
        XCTAssertTrue(client.responds(to: #selector(NSTextFinderClient.drawCharacters(in:forContentView:))))
        let rendered = try bitmap(text) {
            NSColor.yellow.setFill(); text.bounds.fill()
            client.drawCharacters?(in: matches[0], forContentView: text)
        }
        XCTAssertGreaterThan(count(rendered) { max($0.redComponent, $0.greenComponent, $0.blueComponent) < 0.1 }, 80)
        let corner = try XCTUnwrap(rendered.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
        XCTAssertEqual(corner.redComponent, 1, accuracy: 0.01); XCTAssertEqual(corner.greenComponent, 1, accuracy: 0.01)
        XCTAssertEqual(corner.blueComponent, 0, accuracy: 0.01)
    }
    func testSystemIndicatorGlyphPassHasContrastAndRestoresSyntaxAndTemporaryStyles() throws {
        for dark in [true, false] {
            let (text, window) = fixture(dark: dark); _ = window
            let manager = try XCTUnwrap(text.layoutManager), storage = try XCTUnwrap(text.textStorage)
            storage.addAttribute(.foregroundColor, value: NSColor.systemRed, range: matches[0])
            manager.addTemporaryAttribute(.foregroundColor, value: NSColor.blue, forCharacterRange: NSRange(location: 0, length: 2))
            manager.addTemporaryAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, forCharacterRange: matches[0])
            let style = storage.copy() as! NSAttributedString
            let temporary = (0..<storage.length).map { manager.temporaryAttributes(atCharacterIndex: $0, effectiveRange: nil) }
            for (index, match) in matches.enumerated() {
                let rendered = try bitmap(text) {
                    NSColor.yellow.setFill(); text.bounds.fill()
                    // Same glyph pass requested by AppKit with isDrawingFindIndicator == true.
                    text.drawFindGlyphs(in: match, forIndicator: true)
                }
                XCTAssertGreaterThan(count(rendered) { max($0.redComponent, $0.greenComponent, $0.blueComponent) < 0.1 }, 80)
                try export(rendered, name: "find-indicator-\(dark ? "dark" : "light")-\(index)")
            }
            XCTAssertTrue(storage.isEqual(to: style)); XCTAssertEqual(text.string, source)
            for index in 0..<storage.length {
                XCTAssertTrue(NSDictionary(dictionary: temporary[index]).isEqual(to: manager.temporaryAttributes(atCharacterIndex: index, effectiveRange: nil)))
            }
            XCTAssertFalse(text.undoManager?.canUndo ?? true)
        }
    }
    func testGlyphPassRejectsStaleRangesAndPreservesUnicode() throws {
        let (text, window) = fixture(dark: true); _ = window
        text.string = "🌍 café 日本語 ffi"
        let rendered = try bitmap(text) {
            NSColor.yellow.setFill(); text.bounds.fill()
            for range in [NSRange(location: NSNotFound, length: 1), NSRange(location: 0, length: 0), NSRange(location: 100, length: 2), NSRange(location: 0, length: Int.max)] {
                text.drawFindGlyphs(in: range, forIndicator: true)
            }
        }
        XCTAssertEqual(count(rendered) { max($0.redComponent, $0.greenComponent, $0.blueComponent) < 0.1 }, 0)
        let unicode = try bitmap(text) {
            NSColor.yellow.setFill(); text.bounds.fill()
            text.drawFindGlyphs(in: NSRange(location: 3, length: 4), forIndicator: true)
        }
        XCTAssertGreaterThan(count(unicode) { max($0.redComponent, $0.greenComponent, $0.blueComponent) < 0.1 }, 80)
        XCTAssertEqual(text.string, "🌍 café 日本語 ffi")
    }
    func testAllImportedThemesKeepFindTextReadableWithoutChangingSourceOrUndo() async throws {
        let pasteboard = try FindFixture.board()
        defer { pasteboard.clearContents() }
        for theme in ColorTheme.allCases.filter(\.isImported) {
            let (text, window) = fixture(dark: theme.darkAppearance == true); _ = window
            let colors = WorkspaceColors(theme: theme)
            text.backgroundColor = colors.editor; text.textColor = colors.text
            text.selectedTextAttributes = [.backgroundColor: colors.textSelection, .foregroundColor: colors.selectedText]
            text.findHighlightFill = colors.findFill
            text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
            let baseline = try snapshot(text)
            // Native cached-display bitmaps use a device profile. Compare their actual
            // solid glyph color before/after rather than assuming sRGB numeric channels.
            var frequencies: [String: (Int, NSColor)] = [:]
            for y in 0..<baseline.pixelsHigh {
                for x in 0..<baseline.pixelsWide {
                    if let c = baseline.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                        let key = String(format: "%.3f %.3f %.3f", c.redComponent, c.greenComponent, c.blueComponent)
                        frequencies[key] = ((frequencies[key]?.0 ?? 0) + 1, c)
                    }
                }
            }
            let ranked = frequencies.values.sorted { $0.0 > $1.0 }
            XCTAssertGreaterThan(ranked.count, 2)
            let ink = ranked[1].1
            let glyph: (NSColor) -> Bool = { color in
                guard let c = color.usingColorSpace(.deviceRGB) else { return false }
                return abs(c.redComponent - ink.redComponent) < 0.02 && abs(c.greenComponent - ink.greenComponent) < 0.02 && abs(c.blueComponent - ink.blueComponent) < 0.02
            }
            pasteboard.clearContents(); pasteboard.setString("this", forType: .string)
            text.setSelectedRange(matches[0]); text.editorFind.perform(.setSearchString)
            text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
            text.editorFind.perform(.nextMatch)
            try await Task.sleep(for: .milliseconds(30))
            XCTAssertEqual(text.selectedRange(), matches[0]); text.editorFind.finder.cancelFindIndicator()
            text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))
            XCTAssertTrue(text.editorFind.highlightedRanges.contains(matches[0]))
            let highlighted = try snapshot(text), rect = try XCTUnwrap(text.findRects(for: matches[0]).first)
            let before = count(baseline, in: rect, where: glyph), after = count(highlighted, in: rect, where: glyph)
            XCTAssertGreaterThan(before, 80, theme.rawValue)
            XCTAssertGreaterThanOrEqual(after, Int(Double(before) * 0.95), theme.rawValue)
            XCTAssertEqual(text.string, source); XCTAssertFalse(text.undoManager?.canUndo ?? true)
            try export(highlighted, name: "find-theme-\(theme.rawValue)")
        }
    }

}
