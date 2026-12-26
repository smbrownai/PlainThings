import AppKit
import PlainThingsCore

/// Keep the native scroll view at the pane edges and narrow only its text container.
final class EditorScrollView: NSScrollView {
    private(set) var numbers: LineNumberView?

    override func tile() {
        super.tile()
        // AppKit can place Find over the clip view instead of shortening it.
        if isFindBarVisible, let bar = findBarView {
            let frame = contentView.frame
            let bottom = bar.convert(bar.bounds, to: self).maxY
            if bottom > frame.minY {
                contentView.frame = frame.divided(atDistance: min(bottom - frame.minY, frame.height), from: .minYEdge).remainder
            }
        }
        positionNumbers()
    }

    func configureNumbers(_ enabled: Bool, font: NSFont, colors: WorkspaceColors) {
        guard enabled, let storage = (documentView as? PlainTextView)?.textStorage else {
            numbers?.removeFromSuperview()
            numbers = nil
            return
        }
        let gutter = numbers ?? LineNumberView(frame: .zero)
        gutter.configure(storage: storage, font: font, text: colors.text, highlight: colors.lineAccent,
                         background: colors.editor, highContrast: colors.highContrast)
        if numbers == nil {
            gutter.clipsToBounds = true
            numbers = gutter
            addSubview(gutter, positioned: .above, relativeTo: contentView)
        }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if numbers != nil { positionNumbers() }
    }

    private func positionNumbers() {
        guard let numbers, let text = documentView as? PlainTextView else { return }
        let viewport = contentView.frame
        let x = max(0, text.textContainerInset.width - numbers.gutterWidth - contentView.bounds.minX)
        numbers.frame = CGRect(x: viewport.minX + x, y: viewport.minY, width: numbers.gutterWidth, height: viewport.height)
        numbers.refresh()
    }

    var editorWidth = EditorWidth.full {
        didSet { if oldValue != editorWidth { needsLayout = true } }
    }

    override func layout() {
        super.layout()
        updateTextMargins()
    }

    func updateTextMargins() {
        guard let text = documentView as? PlainTextView, let window else { return }
        let base = EditorSessions.horizontalInset
        let margin = base + (text.textContainer?.lineFragmentPadding ?? 0)
        let column = base + editorWidth.extraMargin(windowWidth: window.frame.width,
                                                   available: contentSize.width, normalMargin: margin)
        let inset = max(column, numbers?.gutterWidth ?? 0)
        defer { positionNumbers() }
        if text.textContainerInset.width != inset {
            text.textContainerInset = NSSize(width: inset, height: text.textContainerInset.height)
        }
    }
}

/// Owned by AppModel, so mounted SwiftUI views do not own a buffer's undo lifetime.
@MainActor final class EditorSessions {
    static let horizontalInset: CGFloat = 24
    var scrollViews: [UUID: EditorScrollView] = [:]
    var positions: [UUID: NSPoint] = [:]
    var contentRevisions: [UUID: Int] = [:]
    var externalUndoActions: [UUID: String] = [:]
    func scrollView(for buffer: NoteBuffer) -> EditorScrollView {
        if let existing = scrollViews[buffer.id] { return existing }
        let scroll = EditorScrollView(); scroll.hasVerticalScroller = true
        let text = PlainTextView(frame: .zero)
        text.isRichText = false; text.importsGraphics = false; text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false; text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false; text.isContinuousSpellCheckingEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false; text.isAutomaticLinkDetectionEnabled = false
        text.registerForDraggedTypes(text.registeredDraggedTypes + [.fileURL])
        text.usesFindBar = true; text.isIncrementalSearchingEnabled = true
        text.isVerticallyResizable = true; text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainerInset = NSSize(width: Self.horizontalInset, height: 22); text.autoresizingMask = [.width]
        text.string = buffer.text; text.setAccessibilityLabel("\(buffer.title), \(buffer.language.rawValue) editor")
        if let storage = text.textStorage { text.blocks.attach(storage, manager: text.undoManager) }
        text.blocks.set(buffer.blockBreaks ?? [])
        text.blocks.invalidate = { [weak text, weak scroll] in
            text?.needsDisplay = true
            scroll?.numbers?.refresh()
        }
        scroll.documentView = text; scrollViews[buffer.id] = scroll; contentRevisions[buffer.id] = buffer.contentRevision
        text.blocks.historyChanged = { [weak text] in text?.didChangeText() }
        return scroll
    }
    func capture(_ id: UUID?) {
        guard let id, let scroll = scrollViews[id] else { return }
        positions[id] = scroll.contentView.bounds.origin
    }
    func restore(_ id: UUID) {
        guard let scroll = scrollViews[id], let position = positions[id] else { return }
        scroll.layoutSubtreeIfNeeded(); scroll.contentView.scroll(to: position); scroll.reflectScrolledClipView(scroll.contentView)
    }
    func scrub() {
        for scroll in scrollViews.values {
            if let text = scroll.documentView as? PlainTextView {
                text.delegate = nil; text.scrubForLock()
            }
            scroll.removeFromSuperview()
        }
        retain([])
    }
    func retain(_ ids: Set<UUID>) {
        externalUndoActions = externalUndoActions.filter { ids.contains($0.key) }
        scrollViews = scrollViews.filter { ids.contains($0.key) }; positions = positions.filter { ids.contains($0.key) }
        contentRevisions = contentRevisions.filter { ids.contains($0.key) }
    }
}
