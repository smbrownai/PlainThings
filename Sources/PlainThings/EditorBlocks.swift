import PlainThingsCore
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Tracks structural newlines through native text-storage edits. Text, clipboard,
/// find ranges and exported files all retain their original UTF-16 coordinates.
@MainActor final class EditorBlocks: NSObject {
    private(set) var breaks: [Int] = []
    weak var manager: UndoManager?
    var invalidate: (() -> Void)?
    var historyChanged: (() -> Void)?
    var replacement: [Int]?
    private weak var observedStorage: NSTextStorage?
    private var selectedEmptyBlock: Int?

    func attach(_ storage: NSTextStorage, manager: UndoManager?) {
        if observedStorage !== storage {
            observedStorage = storage
            NotificationCenter.default.addObserver(self, selector: #selector(edited(_:)),
                name: NSTextStorage.willProcessEditingNotification, object: storage)
        }
        if self.manager !== manager {
            if let old = self.manager {
                for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                    NotificationCenter.default.removeObserver(self, name: name, object: old)
                }
            }
            self.manager = manager
            if let manager {
                for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                    NotificationCenter.default.addObserver(self, selector: #selector(finishedHistory),
                        name: name, object: manager)
                }
            }
        }
    }

    @objc private func finishedHistory() { historyChanged?() }

    func set(_ next: [Int], undoable: Bool = false) {
        guard next != breaks else { return }
        if undoable {
            let previous = breaks
            manager?.registerUndo(withTarget: self) { $0.set(previous, undoable: true) }
        }
        breaks = next
        selectedEmptyBlock = nil
        invalidate?()
    }

    @objc private func edited(_ event: Notification) {
        guard replacement != nil || !breaks.isEmpty,
              let storage = event.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters),
              manager?.isUndoing != true, manager?.isRedoing != true else { return }
        let range = storage.editedRange
        let removed = NSRange(location: range.location, length: range.length - storage.changeInLength)
        let next = replacement ?? BufferBlocks.replacing(removed, length: range.length, breaks: breaks)
        set(next, undoable: true)
    }

    // Paragraph spacing is a display attribute. Structural newlines keep their text offsets.
    static let gap: CGFloat = 18
    static let tintOpacity: CGFloat = 0.08
    private static let spacedParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = gap
        return style
    }()
    private var hasSpacedParagraphs = false

    func applySpacing(to storage: NSTextStorage) {
        guard hasSpacedParagraphs || !breaks.isEmpty else { return }
        let source = storage.string as NSString
        var wanted = IndexSet()
        for offset in breaks where offset < source.length {
            let paragraph = source.paragraphRange(for: NSRange(location: offset, length: 1))
            wanted.insert(integersIn: paragraph.location..<NSMaxRange(paragraph))
        }
        var existing = IndexSet()
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if (value as? NSParagraphStyle)?.paragraphSpacing == Self.gap {
                existing.insert(integersIn: range.location..<NSMaxRange(range))
            }
        }
        hasSpacedParagraphs = !wanted.isEmpty
        guard existing != wanted else { return }
        storage.beginEditing()
        for range in existing.subtracting(wanted).rangeView {
            storage.removeAttribute(.paragraphStyle, range: NSRange(range))
        }
        for range in wanted.subtracting(existing).rangeView {
            storage.addAttribute(.paragraphStyle, value: Self.spacedParagraph, range: NSRange(range))
        }
        storage.endEditing()
    }

    /// Paint only the visible portions, including a shaded block whose boundaries are offscreen.
    func decorations(in area: CGRect, firstOffset: Int, lastOffset: Int, nextLineTop: (Int) -> CGFloat?,
                     drawTint: (CGRect) -> Void, drawRule: (CGRect) -> Void) {
        guard !breaks.isEmpty, area.width > 0 else { return }
        var lower = 0, upper = breaks.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if breaks[middle] < firstOffset { lower = middle + 1 } else { upper = middle }
        }
        var block = max(0, lower - 1)
        var top = area.minY
        func shade(to bottom: CGFloat) {
            if !block.isMultiple(of: 2), bottom > top {
                drawTint(CGRect(x: area.minX, y: top, width: area.width, height: bottom - top))
            }
        }
        while block < breaks.count, breaks[block] < lastOffset, let next = nextLineTop(breaks[block] + 1) {
            let y = next - Self.gap / 2
            if y - 1 >= area.maxY { break }
            shade(to: min(y, area.maxY))
            if y + 1 > area.minY {
                drawRule(CGRect(x: area.minX, y: y - 1, width: area.width, height: 2))
            }
            top = max(area.minY, y)
            block += 1
        }
        shade(to: area.maxY)
    }

    func activeRange(_ selection: NSRange, length: Int) -> NSRange {
        BufferBlocks.range(at: TextRange.clamped(selection, length: length).location, length: length, breaks: breaks)
    }

    func selectionForSelectAll(_ current: NSRange, length: Int) -> NSRange? {
        guard !breaks.isEmpty else { return nil }
        let range = activeRange(current, length: length)
        if range == current && (range.length > 0 || selectedEmptyBlock == range.location) {
            selectedEmptyBlock = nil
            return nil
        }
        selectedEmptyBlock = range.length == 0 ? range.location : nil
        return range
    }

    func insertingBlock(at offset: Int) -> [Int] {
        (BufferBlocks.replacing(NSRange(location: offset, length: 0), length: 1, breaks: breaks) + [offset]).sorted()
    }
}
