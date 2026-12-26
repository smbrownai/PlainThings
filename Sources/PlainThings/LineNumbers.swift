#if os(macOS)
import AppKit
typealias NumberView = NSView
typealias NumberFont = NSFont
typealias NumberColor = NSColor
#else
import UIKit
typealias NumberView = UIView
typealias NumberFont = UIFont
typealias NumberColor = UIColor
#endif

/// UTF-16 offsets match the native editors. A final newline starts another line.
struct LineIndex {
    private(set) var starts = [0]

    func line(at offset: Int) -> Int {
        var lower = 0, upper = starts.count
        while lower + 1 < upper {
            let mid = (lower + upper) / 2
            if starts[mid] <= offset { lower = mid } else { upper = mid }
        }
        return lower
    }

    mutating func update(_ text: NSString, range: NSRange, delta: Int) {
        // Include a character on either side to catch CRLF pairs split or joined by edits.
        let begin = max(0, range.location - 1)
        let end = min(text.length, NSMaxRange(range) + 1)
        let first = line(at: begin) + 1
        let after = line(at: end - delta) + 1
        var cursor = begin
        var replacement = [Int]()
        while cursor < end {
            let match = text.rangeOfCharacter(from: .newlines, range: NSRange(location: cursor, length: end - cursor))
            guard match.location != NSNotFound else { break }
            cursor = NSMaxRange(match)
            if text.character(at: cursor - 1) == 13, cursor < text.length, text.character(at: cursor) == 10 { continue }
            replacement.append(cursor)
        }
        if delta != 0 {
            for i in after..<starts.count { starts[i] += delta }
        }
        starts.replaceSubrange(first..<after, with: replacement)
    }
}

final class LineNumberView: NumberView {
    private(set) var index = LineIndex()
    private var font: NumberFont!
    private var ink: NumberColor!
    private var accent: NumberColor!
    private var paper: NumberColor!
    private(set) var gutterWidth: CGFloat = 0

    func configure(storage: NSTextStorage, font editorFont: NumberFont, text: NumberColor,
                   highlight: NumberColor, background: NumberColor, highContrast: Bool) {
        if font == nil {
            index.update(storage.string as NSString, range: NSRange(location: 0, length: storage.length), delta: storage.length)
            NotificationCenter.default.addObserver(self, selector: #selector(edited(_:)),
                name: NSTextStorage.didProcessEditingNotification, object: storage)
            #if os(iOS)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            #endif
        }
        let size = max(8, editorFont.pointSize * 0.88)
        #if os(macOS)
        font = NSFont(descriptor: editorFont.fontDescriptor, size: size) ?? editorFont
        #else
        font = editorFont.withSize(size)
        #endif
        ink = text.withAlphaComponent(highContrast ? 0.85 : 0.56)
        accent = highlight
        paper = background
        updateWidth()
        refresh()
    }

    @objc private func edited(_ note: Notification) {
        guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
        index.update(storage.string as NSString, range: storage.editedRange, delta: storage.changeInLength)
        updateWidth()
        refresh()
    }

    private func updateWidth() {
        let digits = max(2, String(index.starts.count).count)
        let width = ceil(("0" as NSString).size(withAttributes: [.font: font!]).width * CGFloat(digits)) + 18
        guard width != gutterWidth else { return }
        gutterWidth = width
        #if os(macOS)
        superview?.needsLayout = true
        #else
        superview?.setNeedsLayout()
        #endif
    }

    func refresh() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif

    struct Row {
        let number: Int
        let middle: CGFloat
        let current: Bool
    }

    func visibleRows() -> [Row] {
        #if os(macOS)
        guard let scroll = superview as? EditorScrollView, let view = scroll.documentView as? PlainTextView,
              let manager = view.layoutManager, let container = view.textContainer else { return [] }
        let textLineHeight = manager.defaultLineHeight(for: view.font ?? font)
        let origin = view.textContainerOrigin
        let visible = view.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        let top = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location
        let selection = view.selectedRange().location
        #else
        guard let view = superview as? PairTextView else { return [] }
        let point = CGPoint(x: view.textContainerInset.left + view.textContainer.lineFragmentPadding, y: view.bounds.minY)
        let top = point.y <= view.textContainerInset.top ? 0 : view.closestPosition(to: point).map { view.offset(from: view.beginningOfDocument, to: $0) } ?? 0
        let selection = view.selectedRange.location
        #endif
        let active = index.line(at: selection)
        var rows = [Row]()
        let firstLine = max(0, index.line(at: top) - 1)
        let breaks = view.blocks.breaks
        // Find the block containing the first visible line, then advance with the gutter.
        var nextBreak = 0, upper = breaks.count
        while nextBreak < upper {
            let mid = nextBreak + (upper - nextBreak) / 2
            if breaks[mid] < index.starts[firstLine] { nextBreak = mid + 1 } else { upper = mid }
        }
        var blockStartLine = nextBreak == 0 ? 0 : index.line(at: breaks[nextBreak - 1] + 1)
        for i in firstLine..<index.starts.count {
            let offset = index.starts[i]
            while nextBreak < breaks.count && breaks[nextBreak] < offset {
                blockStartLine = i
                nextBreak += 1
            }
            #if os(macOS)
            let rect: CGRect
            if offset == view.textStorage?.length {
                rect = manager.extraLineFragmentRect
            } else {
                guard offset < (view.textStorage?.length ?? 0) else { break }
                rect = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil)
            }
            let height = rect.height > 0 ? min(rect.height, textLineHeight) : textLineHeight
            let y = rect.minY - visible.minY
            #else
            guard let position = view.position(from: view.beginningOfDocument, offset: offset) else { break }
            let rect = view.lineCaret(at: position)
            let height = rect.height > 0 ? rect.height : font.pointSize * 1.4
            let y = rect.minY - view.bounds.minY
            #endif
            if y >= bounds.height { break }
            if y + height > 0 { rows.append(Row(number: i - blockStartLine + 1, middle: y + height / 2, current: i == active)) }
        }
        return rows
    }

    override func draw(_ rect: CGRect) {
        paper.setFill()
        #if os(macOS)
        bounds.fill()
        #else
        UIRectFill(bounds)
        #endif
        for row in visibleRows() {
            let value = String(row.number) as NSString
            let color: NumberColor = row.current ? accent : ink
            let attributes: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: color]
            let size = value.size(withAttributes: attributes)
            value.draw(at: CGPoint(x: bounds.width - size.width - 8, y: round(row.middle - size.height / 2)),
                       withAttributes: attributes)
        }
    }
}
