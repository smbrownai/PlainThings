import AppKit

/// Own the public finder so match feedback does not depend on the transient
/// system indicator or the Find field being the first responder.
@MainActor final class EditorFindController {
    let finder = NSTextFinder()
    private let client: EditorFindClient
    private(set) var highlightedRanges: [NSRange] = []
    private weak var text: PlainTextView?
    private weak var scroll: NSScrollView?
    private var matchesObserver: NSKeyValueObservation?
    private var visibilityObserver: NSKeyValueObservation?
    private var lastFindChange = NSPasteboard(name: .find).changeCount
    private var queryObserver: NSObjectProtocol?
    private var active = false
    private var navigationRange: NSRange?
    private var matchEnds: [Int] = []
    private var changePending = false
    isolated deinit {
        matchesObserver?.invalidate(); visibilityObserver?.invalidate()
        if let queryObserver { NotificationCenter.default.removeObserver(queryObserver) }
        finder.cancelFindIndicator(); finder.client = nil; finder.findBarContainer = nil
    }
    init(text: PlainTextView) {
        self.text = text; client = EditorFindClient(text: text)
        finder.client = client; finder.isIncrementalSearchingEnabled = true
        finder.incrementalSearchingShouldDimContentView = false
        matchesObserver = finder.observe(\.incrementalMatchRanges, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshHighlights() }
        }
        queryObserver = NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: nil, queue: .main) { [weak self] notification in
            guard let control = notification.object as? NSView else { return }
            MainActor.assumeIsolated {
                guard let self, let bar = self.scroll?.findBarView, control.isDescendant(of: bar) else { return }
                if let field = control as? NSSearchField {
                    self.text?.recordFindChange(field.stringValue, after: self.lastFindChange)
                    self.lastFindChange = NSPasteboard(name:.find).changeCount
                }
                self.navigationRange = nil; self.refreshHighlights()
            }
        }
    }
    func perform(_ action: NSTextFinder.Action) {
        guard let text, let scroll = text.enclosingScrollView else { return }
        if self.scroll !== scroll {
            self.scroll = scroll; finder.findBarContainer = scroll
            visibilityObserver = scroll.observe(\.isFindBarVisible, options: [.new]) { [weak self] scroll, _ in
                MainActor.assumeIsolated {
                    self?.active = scroll.isFindBarVisible
                    if !scroll.isFindBarVisible { self?.navigationRange = nil }
                    self?.refreshHighlights()
                }
            }
        }
        if action == .showFindInterface || action == .showReplaceInterface || action == .nextMatch || action == .previousMatch { active = true }
        if action == .hideFindInterface { active = false; navigationRange = nil }
        let replaces = [.replace, .replaceAll, .replaceAllInSelection, .replaceAndFind].contains(action)
        if replaces { text.breakUndoCoalescing(); text.undoManager?.beginUndoGrouping() }
        finder.performAction(action)
        if replaces { text.undoManager?.endUndoGrouping(); text.breakUndoCoalescing() }
        if action == .nextMatch || action == .previousMatch { navigationRange = text.selectedRange() }
        refreshHighlights()
    }
    func willChangeText() { changePending = true; navigationRange = nil; finder.noteClientStringWillChange() }
    func didChangeText() {
        if !changePending { finder.noteClientStringWillChange() }
        changePending = false; navigationRange = nil; refreshHighlights()
    }
    func refreshHighlights() {
        guard let text else { return }
        var ranges = finder.incrementalMatchRanges.map(\.rangeValue)
        if let range = navigationRange, range.length > 0, !ranges.contains(range) { ranges.append(range) }
        highlightedRanges = active ? ranges.sorted { $0.location < $1.location } : []
        var end = 0
        matchEnds = highlightedRanges.map { end = max(end, NSMaxRange($0)); return end }
        text.needsDisplay = true
    }
    var highlightRects: [NSRect] { highlightedRanges.flatMap { text?.findRects(for: $0) ?? [] } }
    // Called from NSTextView.drawBackground, before glyphs and never in a view above them.
    func drawBackground(in dirtyRect: NSRect) {
        guard let text else { return }
        guard !highlightedRanges.isEmpty, let manager = text.layoutManager, let container = text.textContainer else { return }
        let bounds = dirtyRect.insetBy(dx: -2, dy: -2).offsetBy(dx: -text.textContainerOrigin.x, dy: -text.textContainerOrigin.y)
        let glyphs = manager.glyphRange(forBoundingRect: bounds, in: container)
        let dirty = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Prefix maxima also handle a navigation selection overlapping another match.
        var lo = 0, hi = matchEnds.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if matchEnds[mid] <= dirty.location { lo = mid + 1 } else { hi = mid }
        }
        for range in highlightedRanges.dropFirst(lo) {
            if range.location >= NSMaxRange(dirty) { break }
            if NSMaxRange(range) <= dirty.location { continue }
            for rect in text.findRects(for: range) where rect.intersects(dirtyRect) {
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: 0), xRadius: 2, yRadius: 2)
                (text.findHighlightFill ?? NSColor.systemYellow.withAlphaComponent(0.25)).setFill(); path.fill()
                NSColor.systemOrange.withAlphaComponent(0.9).setStroke()
                path.lineWidth = range == text.selectedRange() ? 1.5 : 0.7; path.stroke()
            }
        }
    }
}

// AppKit invokes the text-finder client on the UI thread; this older Objective-C
// protocol has no actor annotation in the SDK.
@MainActor private final class EditorFindClient: NSObject, @preconcurrency NSTextFinderClient {
    weak var text: PlainTextView?
    init(text: PlainTextView) { self.text = text }
    var string: String { text?.string ?? "" }
    var isSelectable: Bool { text?.isSelectable ?? false }
    var isEditable: Bool { text?.isEditable ?? false }
    var allowsMultipleSelection: Bool { false }
    var firstSelectedRange: NSRange { text?.selectedRange() ?? NSRange(location: 0, length: 0) }
    var selectedRanges: [NSValue] {
        get { text?.selectedRanges ?? [] }
        set { text?.selectedRanges = newValue }
    }
    func scrollRangeToVisible(_ range: NSRange) { text?.scrollRangeToVisible(range) }
    func shouldReplaceCharacters(inRanges ranges: [NSValue], with strings: [String]) -> Bool {
        guard isEditable, ranges.count == strings.count else { return false }
        return ranges.allSatisfy { $0.rangeValue.location != NSNotFound && NSMaxRange($0.rangeValue) <= (string as NSString).length }
    }
    func replaceCharacters(in range: NSRange, with string: String) { text?.insertText(string, replacementRange: range) }
    func didReplaceCharacters() { text?.breakUndoCoalescing() }
    func contentView(at index: Int, effectiveCharacterRange outRange: NSRangePointer) -> NSView {
        outRange.pointee = NSRange(location: 0, length: (string as NSString).length)
        return text ?? NSView()
    }
    func drawCharacters(in range: NSRange, forContentView view: NSView) {
        guard let text, view === text else { return }
        text.drawFindGlyphs(in: range, forIndicator: view.isDrawingFindIndicator)
    }
    func rects(forCharacterRange range: NSRange) -> [NSValue]? { text?.findRects(for: range).map(NSValue.init(rect:)) }
    var visibleCharacterRanges: [NSValue] {
        guard let text, let manager = text.layoutManager, let container = text.textContainer else { return [] }
        let rect = text.visibleRect.offsetBy(dx: -text.textContainerOrigin.x, dy: -text.textContainerOrigin.y)
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: container)
        return [NSValue(range: manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))]
    }
}

extension PlainTextView {
    /// AppKit has already drawn the Find indicator background. Draw only glyphs here;
    /// replaying NSTextView.draw would cover the indicator and lose foreground contrast.
    func drawFindGlyphs(in range: NSRange, forIndicator: Bool) {
        guard range.location != NSNotFound, range.length > 0,
              range.location <= (string as NSString).length,
              range.length <= (string as NSString).length - range.location,
              let manager = layoutManager else { return }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Expand to whole glyphs (ligatures/Unicode) and restore any existing temporary styling.
        var colors: [(NSRange, Any)] = []
        if forIndicator {
            var index = characters.location
            while index < NSMaxRange(characters) {
                var effective = NSRange()
                let value = manager.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: &effective)
                let run = NSIntersectionRange(effective, characters)
                if let value { colors.append((run, value)) }
                index = NSMaxRange(run)
            }
            manager.addTemporaryAttribute(.foregroundColor, value: NSColor.black, forCharacterRange: characters)
        }
        defer {
            if forIndicator {
                manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: characters)
                for (range, color) in colors { manager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: range) }
            }
        }
        manager.drawGlyphs(forGlyphRange: glyphs, at: textContainerOrigin)
    }

    func findRects(for range: NSRange) -> [NSRect] {
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= (string as NSString).length,
              let manager = layoutManager, let container = textContainer else { return [] }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rects: [NSRect] = []
        manager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
            rects.append(rect.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y))
        }
        return rects
    }
}
