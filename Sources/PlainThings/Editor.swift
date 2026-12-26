import AppKit
import SwiftUI
import PlainThingsCore

final class PlainTextView: NSTextView {
    let blocks = EditorBlocks()
    var dividerColor = NSColor.controlAccentColor
    @objc func insertEditorBlock(_ sender: Any?) { newBlock() }
    func newBlock() {
        guard isEditable, canEditBuffer?() != false, !hasMarkedText() else { return }
        let end = NSMaxRange(blocks.activeRange(selectedRange(), length: string.utf16.count))
        blocks.replacement = blocks.insertingBlock(at: end)
        defer { blocks.replacement = nil }
        breakUndoCoalescing()
        insertText("\n", replacementRange: NSRange(location: end, length: 0))
        setSelectedRange(NSRange(location: end + 1, length: 0))
        breakUndoCoalescing()
        undoManager?.setActionName("New Block")
        window?.makeFirstResponder(self)
        scrollRangeToVisible(selectedRange())
    }
    override func selectAll(_ sender: Any?) {
        if let range = blocks.selectionForSelectAll(selectedRange(), length: string.utf16.count) {
            setSelectedRange(range)
        } else { super.selectAll(sender) }
    }

    private let localUndo = UndoManager()
    private let cursorView = EditorCursorView(frame: .zero)
    private var neutralSelectionAttributes: [NSAttributedString.Key: Any]?
    func configureSelectionColors(_ colors: WorkspaceColors) {
        if colors.usesPreset {
            if neutralSelectionAttributes == nil { neutralSelectionAttributes = selectedTextAttributes }
            selectedTextAttributes = [.backgroundColor: colors.textSelection, .foregroundColor: colors.selectedText]
        } else if let original = neutralSelectionAttributes {
            selectedTextAttributes = original; neutralSelectionAttributes = nil
        }
    }
    var findHighlightFill: NSColor?
    var cursorColor: NSColor = .textInsertionPointColor { didSet { cursorView.color = cursorColor } }
    private let cursorBlink = CursorBlinkController()
    private var cursorObservers: [NSObjectProtocol] = []
    private var updatingCursor = false
    private var pairingKeyboardInput = false
    var canEditBuffer: (() -> Bool)?
    var fileImportToken:(()->UUID?)?
    var importFileURLs:(([URL],UUID)->Bool)?
    private var fileDragToken:UUID?
    private func fileDragOperation(_ sender:any NSDraggingInfo)->NSDragOperation {
        guard let token=fileDragToken,token==fileImportToken?(),FileDropURLs.read(sender.draggingPasteboard).contains(where:DocumentImport.supportsDrop) else{return []}
        return .copy
    }
    override func draggingEntered(_ sender:any NSDraggingInfo)->NSDragOperation {
        if FileDropURLs.containsFiles(sender.draggingPasteboard){fileDragToken=fileImportToken?();return fileDragOperation(sender)}
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender:any NSDraggingInfo)->NSDragOperation {
        if FileDropURLs.containsFiles(sender.draggingPasteboard){return fileDragOperation(sender)}
        return super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender:(any NSDraggingInfo)?){fileDragToken=nil;super.draggingExited(sender)}
    override func prepareForDragOperation(_ sender:any NSDraggingInfo)->Bool {
        if FileDropURLs.containsFiles(sender.draggingPasteboard){return !fileDragOperation(sender).isEmpty}
        return super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender:any NSDraggingInfo)->Bool {
        if FileDropURLs.containsFiles(sender.draggingPasteboard){
            defer{fileDragToken=nil}
            guard let token=fileDragToken,token==fileImportToken?() else{return false}
            return importFileURLs?(FileDropURLs.read(sender.draggingPasteboard),token) ?? false
        }
        return super.performDragOperation(sender)
    }
    private var findOwner:Int?
    func recordFindChange(_ value: String, after previous: Int) {
        let paste = NSPasteboard(name: .find)
        if paste.changeCount != previous, paste.string(forType: .string)?.utf8.elementsEqual(value.utf8) == true { findOwner = paste.changeCount }
    }
    private var storedFindController: EditorFindController?
    var editorFind: EditorFindController {
        if let storedFindController { return storedFindController }
        let controller = EditorFindController(text: self); storedFindController = controller; return controller
    }
    func scrubForLock() {
        fileDragToken=nil;fileImportToken=nil;importFileURLs=nil
        isEditable = false; isSelectable = false
        let paste=NSPasteboard(name:.find)
        if findOwner == paste.changeCount {paste.clearContents()}
        findOwner=nil
        storedFindController?.finder.cancelFindIndicator()
        storedFindController?.finder.client = nil; storedFindController?.finder.findBarContainer = nil; storedFindController = nil
        blocks.set([]); blocks.replacement = nil
        localUndo.removeAllActions(); string = ""; setAccessibilityLabel("Locked buffer")
        cursorBlink.setActive(false)
    }
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        defer { storedFindController?.drawBackground(in: rect) }
        guard !blocks.breaks.isEmpty, let manager = layoutManager, let container = textContainer else { return }
        let origin = textContainerOrigin
        let column = bounds.insetBy(dx: origin.x, dy: 0)
        let area = column.intersection(rect)
        guard !area.isNull else { return }
        // AppKit may repaint only a narrow strip while scrolling. Block membership
        // depends on the rows in that strip, including lines shorter than its x offset.
        let sample = NSRect(x: 0, y: area.minY - origin.y - EditorBlocks.gap,
                            width: column.width, height: area.height + 2 * EditorBlocks.gap)
        let glyphs = manager.glyphRange(forBoundingRect: sample, in: container)
        let visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        blocks.decorations(in: area, firstOffset: visible.location, lastOffset: NSMaxRange(visible), nextLineTop: { offset in
            guard let length = manager.textStorage?.length, offset <= length else { return nil }
            let line = offset == length ? manager.extraLineFragmentRect :
                manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil)
            return line.minY + origin.y
        }, drawTint: { band in
            self.dividerColor.withAlphaComponent(EditorBlocks.tintOpacity).setFill()
            band.fill()
        }, drawRule: { rule in
            self.dividerColor.setFill()
            rule.fill()
        })
    }
    override func performTextFinderAction(_ sender: Any?) {
        guard let sender = sender as? NSValidatedUserInterfaceItem, let action = NSTextFinder.Action(rawValue: sender.tag) else { return }
        let previous = NSPasteboard(name:.find).changeCount
        editorFind.perform(action)
        if action == .setSearchString, previous != NSPasteboard(name:.find).changeCount { findOwner=NSPasteboard(name:.find).changeCount }
    }
    override func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard canEditBuffer?() != false else { return false }
        let allowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        if allowed, replacementString != nil { storedFindController?.willChangeText() }
        return allowed
    }
    var autoCloseBrackets = true
    var autoCloseQuotes = true
    private(set) var cursorShape: CursorShape = .line
    private(set) var cursorBlinkRate: CursorBlinkRate = .normal
    isolated deinit {
        cursorObservers.forEach { NotificationCenter.default.removeObserver($0) }
        cursorBlink.setActive(false)
    }
    override var undoManager: UndoManager? { localUndo }
    override var shouldDrawInsertionPoint: Bool { false }
    @objc func indentBufferText(_ sender: Any?) { changeIndentation(removing: false) }
    @objc func outdentBufferText(_ sender: Any?) { changeIndentation(removing: true) }
    override func insertTab(_ sender: Any?) {
        let range = selectedRange()
        if !hasMarkedText(), range.length > 0, (string as NSString).substring(with: range).contains(where: { $0.isNewline }) {
            changeIndentation(removing: false)
        } else { super.insertTab(sender) }
    }
    override func insertBacktab(_ sender: Any?) {
        if hasMarkedText() { super.insertBacktab(sender) } else { changeIndentation(removing: true) }
    }
    private func changeIndentation(removing: Bool) {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1 else { return }
        let source = string as NSString; let selection = selectedRange()
        guard selection.location != NSNotFound, NSMaxRange(selection) <= source.length else { return }
        // A selection ending at the next line's start does not include that line.
        let covered = NSRange(location: selection.location, length: max(0, selection.length - 1))
        let lines = source.lineRange(for: covered)
        let original = source.substring(with: lines)
        var changed = ""; var offset = 0; var firstDelta = 0
        while offset < (original as NSString).length {
            let local = original as NSString
            let lineRange = local.lineRange(for: NSRange(location: offset, length: 0))
            let line = local.substring(with: lineRange)
            var removed = 0
            if removing {
                if line.hasPrefix("\t") { removed = 1 }
                else { removed = line.prefix(4).prefix(while: { $0 == " " }).count }
                changed += String(line.dropFirst(removed))
            } else { changed += "\t" + line }
            if offset == 0 { firstDelta = removing ? -removed : 1 }
            offset = NSMaxRange(lineRange)
        }
        if original.isEmpty, !removing { changed = "\t"; firstDelta = 1 }
        guard changed != original else { return }
        breakUndoCoalescing(); insertText(changed, replacementRange: lines); breakUndoCoalescing()
        if selection.length == 0 {
            setSelectedRange(NSRange(location: max(lines.location, selection.location + firstDelta), length: 0))
        } else { setSelectedRange(NSRange(location: lines.location, length: changed.utf16.count)) }
        undoManager?.setActionName(removing ? "Outdent" : "Indent")
    }
    // Use an app-local overlay so custom blink timing never changes macOS defaults.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {}
    func configureEditor(autoCloseBrackets: Bool, autoCloseQuotes: Bool, shape: CursorShape, blinkRate: CursorBlinkRate) {
        self.autoCloseBrackets = autoCloseBrackets; self.autoCloseQuotes = autoCloseQuotes
        let changed = cursorShape != shape || cursorBlinkRate != blinkRate
        cursorShape = shape; cursorBlinkRate = blinkRate; cursorView.shape = shape
        cursorBlink.configure(rate: blinkRate)
        refreshCursor(restart: changed)
    }
    override func keyDown(with event: NSEvent) {
        let previous = pairingKeyboardInput
        pairingKeyboardInput = event.modifierFlags.intersection([.command, .control]).isEmpty
        defer { pairingKeyboardInput = previous }
        super.keyDown(with: event)
    }
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        // Interpret the keyboard through the input method first, so full-width and
        // composed punctuation are not replaced with an ASCII pair.
        let text = (insertString as? String) ?? (insertString as? NSAttributedString)?.string
        if pairingKeyboardInput, replacementRange.location == NSNotFound || replacementRange == selectedRange(),
           let text, handleTypedCharacter(text) { return }
        super.insertText(insertString, replacementRange: replacementRange)
    }
    /// Called only for direct keyboard typing, never for paste or programmatic edits.
    @discardableResult func handleTypedCharacter(_ character: String) -> Bool {
        guard character.utf16.count == 1, !hasMarkedText(), isEditable, selectedRanges.count == 1 else { return false }
        var pairs: [String: String] = [:]
        if autoCloseBrackets { pairs.merge(["(": ")", "[": "]", "{": "}"]) { _, new in new } }
        if autoCloseQuotes { pairs.merge(["\"": "\"", "'": "'"]) { _, new in new } }
        let source = string as NSString; let range = selectedRange()
        guard range.location != NSNotFound, NSMaxRange(range) <= source.length else { return false }
        let quote = character == "\"" || character == "'"
        var backslashes = 0; var index = range.location
        while index > 0 && source.character(at: index - 1) == 92 { backslashes += 1; index -= 1 }
        if quote && backslashes % 2 == 1 { return false }
        if range.length == 0, range.location < source.length,
           pairs.values.contains(character), source.substring(with: NSRange(location: range.location, length: 1)) == character {
            setSelectedRange(NSRange(location: range.location + 1, length: 0)); return true
        }
        guard let closer = pairs[character] else { return false }
        if quote && range.length == 0 && range.location > 0 {
            let previous = source.substring(with: NSRange(location: range.location - 1, length: 1))
            if previous.rangeOfCharacter(from: .alphanumerics) != nil || previous == "_" { return false }
        }
        let selected = source.substring(with: range)
        breakUndoCoalescing()
        super.insertText(character + selected + closer, replacementRange: range)
        setSelectedRange(NSRange(location: range.location + 1, length: range.length))
        breakUndoCoalescing(); return true
    }
    override func deleteBackward(_ sender: Any?) {
        let range = selectedRange(); let source = string as NSString
        if !hasMarkedText(), selectedRanges.count == 1, range.length == 0,
           range.location > 0, range.location < source.length {
            let pair = source.substring(with: NSRange(location: range.location - 1, length: 2))
            if (autoCloseBrackets && ["()", "[]", "{}"].contains(pair)) || (autoCloseQuotes && ["\"\"", "''"].contains(pair)) {
                breakUndoCoalescing()
                insertText("", replacementRange: NSRange(location: range.location - 1, length: 2))
                breakUndoCoalescing(); return
            }
        }
        super.deleteBackward(sender)
    }
    override func didChangeText() { super.didChangeText(); refreshCursor(restart: true); storedFindController?.didChangeText() }
    override func setSelectedRange(_ charRange: NSRange) { super.setSelectedRange(charRange); refreshCursor(restart: true); storedFindController?.refreshHighlights() }
    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag); refreshCursor(restart: restartFlag)
    }
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        Task { @MainActor [weak self] in self?.refreshCursor(restart: true) }
        return result
    }
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { cursorBlink.setActive(false) }; return result
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cursorObservers.forEach { NotificationCenter.default.removeObserver($0) }; cursorObservers = []
        if let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                cursorObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.refreshCursor(restart: true) }
                })
            }
        }
        refreshCursor(restart: true)
    }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); refreshCursor(restart: false); storedFindController?.refreshHighlights() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); cursorView.needsDisplay = true }
    var insertionPointIsInView: Bool {
        window?.firstResponder === self && selectedRange().length == 0 && visibleRect.intersects(cursorView.frame)
    }

    func revealInsertionPointAfterLayout() {
        let selection = selectedRange()
        layoutManager?.ensureLayout(forCharacterRange: selection)
        scrollRangeToVisible(selection)
        synchronizeCursorAfterLayout()
    }

    /// Attribute/layout batches can move the native caret after their last insertion-state callback.
    /// Synchronize the overlay once the caller has finished layout/viewport restoration.
    func synchronizeCursorAfterLayout() { refreshCursor(restart: false) }
    private func refreshCursor(restart: Bool) {
        guard !updatingCursor else { return }; updatingCursor = true; defer { updatingCursor = false }
        guard window != nil else { cursorBlink.setActive(false); return }
        if cursorView.superview == nil {
            cursorView.isHidden = true; cursorView.setAccessibilityElement(false); addSubview(cursorView)
            cursorBlink.onChange = { [weak self] visible in self?.cursorView.isHidden = !visible }
        }
        guard let window, window.isKeyWindow, window.firstResponder === self, isEditable,
              !isHiddenOrHasHiddenAncestor, selectedRanges.count == 1, selectedRange().length == 0 else {
            cursorBlink.setActive(false); return
        }
        let selection = selectedRange()
        let screenRect = firstRect(forCharacterRange: selection, actualRange: nil)
        var caret = convert(window.convertFromScreen(screenRect), from: nil)
        // After a final Return, firstRect can still point at the previous line.
        if selection.location == textStorage?.length, selection.location > 0,
           let manager = layoutManager, let container = textContainer,
           manager.extraLineFragmentTextContainer === container {
            let line = manager.extraLineFragmentRect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            if line.height > 0 && (caret.midY < line.minY || caret.midY >= line.maxY) {
                caret = NSRect(x: line.minX + container.lineFragmentPadding, y: line.minY, width: 0, height: line.height)
            }
        }
        guard caret.minX.isFinite, caret.minY.isFinite, caret.height > 0 else { cursorBlink.setActive(false); return }
        cursorView.frame = EditorCursorView.drawingRect(for: caret, shape: cursorShape, font: font ?? .monospacedSystemFont(ofSize: 14, weight: .regular))
        cursorBlink.setActive(true, restart: restart)
    }
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
    override func pasteAsPlainText(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { NSSound.beep(); return }
        insertText(text, replacementRange: selectedRange())
    }
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let text = pboard.string(forType: .string) else { return false }
        insertText(text, replacementRange: selectedRange()); return true
    }
}

struct EditorConfiguration {
    var checkSpelling = false
    var theme: ColorTheme = .system
    var highContrast = false
    var fontSize = 14.0
    var fontChoice: EditorFontChoice = .jetBrainsMono
    var wrap = true
    var showLineNumbers = false
    var editorWidth = EditorWidth.full
    var autoCloseBrackets = true
    var autoCloseQuotes = true
    var cursorShape: CursorShape = .line
    var cursorBlinkRate: CursorBlinkRate = .normal
}

struct NativeEditor: NSViewRepresentable {
    @Bindable var model: AppModel
    let buffer: NoteBuffer
    var fontSize: Double
    var wrap: Bool
    @AppStorage("showLineNumbers") private var showLineNumbers = false
    @AppStorage(EditorWidth.preferenceKey) private var editorWidth = EditorWidth.full
    @AppStorage("appearance") private var appearance = "System"
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("editorFont") private var fontChoice = EditorFontChoice.jetBrainsMono.rawValue
    @AppStorage("checkSpelling") private var checkSpelling = false
    @AppStorage("autoCloseBrackets") private var autoCloseBrackets = true
    @AppStorage("autoCloseQuotes") private var autoCloseQuotes = true
    @AppStorage("cursorShape") private var cursorShape = CursorShape.line.rawValue
    @AppStorage("cursorBlinkRate") private var cursorBlinkRate = CursorBlinkRate.normal.rawValue

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeNSView(context: Context) -> NSView {
        let container = NSView(); container.setAccessibilityLabel("Buffer editor")
        return container
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.pending.values.forEach { $0.cancel() }; coordinator.pending.removeAll()
        if let id = coordinator.displayedID, let scroll = coordinator.model.editorSessions.scrollViews[id], scroll.superview === nsView {
            coordinator.model.editorSessions.capture(id)
            (scroll.documentView as? NSTextView)?.delegate = nil
        }
        nsView.subviews.forEach { $0.removeFromSuperview() }
    }
    func updateNSView(_ container: NSView, context: Context) {
        context.coordinator.render(buffer, in: container, configuration: EditorConfiguration(
            checkSpelling: checkSpelling, theme: .saved(appearance), highContrast: contrast == .increased, fontSize: fontSize, fontChoice: .saved(fontChoice), wrap: wrap, showLineNumbers: showLineNumbers, editorWidth: editorWidth, autoCloseBrackets: autoCloseBrackets, autoCloseQuotes: autoCloseQuotes,
            cursorShape: CursorShape(rawValue: cursorShape) ?? .line,
            cursorBlinkRate: CursorBlinkRate(rawValue: cursorBlinkRate) ?? .normal))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var model: AppModel
        var displayedID: UUID?
        var identities: [ObjectIdentifier: UUID] = [:]
        var styles: [UUID: String] = [:]
        var scheduledRevisions: [UUID: Int] = [:]
        var appearances: [UUID: String] = [:]
        var pending: [UUID: Task<Void, Never>] = [:]
        private var membership = -1
        private var widths: [UUID: CGFloat] = [:]
        var largeStyled: Set<UUID> = []
        var updating = false
        init(model: AppModel) { self.model = model }
        func render(_ buffer: NoteBuffer, in container: NSView, configuration: EditorConfiguration = EditorConfiguration()) {
            guard model.canEdit else { return }
            let fontSize = configuration.fontSize; let wrap = configuration.wrap
            let autoCloseBrackets = configuration.autoCloseBrackets; let autoCloseQuotes = configuration.autoCloseQuotes
            let cursorShape = configuration.cursorShape.rawValue; let cursorBlinkRate = configuration.cursorBlinkRate.rawValue
            let coordinator = self
            let scroll = model.editorSessions.scrollView(for: buffer)
            guard let text = scroll.documentView as? PlainTextView else { return }
            if text.isContinuousSpellCheckingEnabled != configuration.checkSpelling {
                text.isContinuousSpellCheckingEnabled = configuration.checkSpelling
            }
            let editingID=buffer.id
            text.canEditBuffer = { [weak model = self.model] in model?.editable(editingID) ?? false }
            text.fileImportToken = { [weak model=self.model] in model?.fileImportToken }
            text.importFileURLs = { [weak model=self.model] urls,token in model?.importDocumentURLs(urls,token:token,drop:true) ?? false }
            text.delegate = coordinator; coordinator.identities[ObjectIdentifier(text)] = buffer.id
            text.setAccessibilityLabel("\(buffer.title), \(buffer.language.rawValue) editor")
            let mounting = scroll.superview !== container
            if scroll.superview !== container {
                model.editorSessions.capture(coordinator.displayedID)
                container.subviews.forEach { $0.removeFromSuperview() }
                scroll.frame = container.bounds; scroll.autoresizingMask = [.width, .height]; container.addSubview(scroll)
                let id = buffer.id
                Task { @MainActor [model = self.model, weak scroll, weak container] in
                    guard scroll?.superview === container else { return }
                    container?.layoutSubtreeIfNeeded(); model.editorSessions.restore(id)
                    container?.window?.makeFirstResponder(text)
                }
            }
            scroll.editorWidth = configuration.editorWidth
            coordinator.displayedID = buffer.id
            coordinator.updating = true
            if model.editorSessions.contentRevisions[buffer.id] != buffer.contentRevision && !text.hasMarkedText() {
                let action = model.editorSessions.externalUndoActions.removeValue(forKey: buffer.id)
                if action != nil { text.breakUndoCoalescing() }
                let old = text.selectedRange()
                text.blocks.replacement = buffer.blockBreaks ?? []
                text.insertText(buffer.text, replacementRange: NSRange(location: 0, length: (text.string as NSString).length))
                text.blocks.set(buffer.blockBreaks ?? [], undoable: true)
                text.blocks.replacement = nil
                if let action { text.undoManager?.setActionName(action); text.breakUndoCoalescing() }
                text.setSelectedRange(TextRange.clamped(model.selections[buffer.id] ?? NSRange(location: old.location, length: 0), length: (buffer.text as NSString).length))
                model.editorSessions.contentRevisions[buffer.id] = buffer.contentRevision
            }
            let colors = WorkspaceColors(theme: configuration.theme, highContrast: configuration.highContrast)
            let font = EditorFont.font(size: fontSize, choice: configuration.fontChoice)
            scroll.configureNumbers(configuration.showLineNumbers, font: font, colors: colors)
            scroll.updateTextMargins()
            let changedStyle = coordinator.styles[buffer.id] != "\(buffer.language.rawValue)-\(font.fontName)-\(fontSize)-\(wrap)-\(configuration.theme.rawValue)-\(configuration.highContrast)"
            let fontChanged = text.font != font
            let viewport = !mounting && fontChanged ? scroll.contentView.bounds.origin : nil
            let selectedRanges = text.selectedRanges
            if fontChanged {
                text.font = font
                if text.selectedRanges != selectedRanges { text.selectedRanges = selectedRanges }
            }
            text.backgroundColor = colors.editor; scroll.backgroundColor = colors.editor; text.insertionPointColor = .clear
            if text.dividerColor != colors.lineAccent {
                text.dividerColor = colors.lineAccent
                text.needsDisplay = true
            }
            text.cursorColor = colors.cursor
            text.findHighlightFill = colors.findFill
            text.configureSelectionColors(colors)
            if changedStyle || coordinator.appearances[buffer.id] != text.effectiveAppearance.name.rawValue { text.textColor = colors.text }
            if changedStyle || mounting || widths[buffer.id] != scroll.contentSize.width {
                scroll.hasHorizontalScroller = !wrap
                text.isHorizontallyResizable = !wrap
                text.textContainer?.widthTracksTextView = wrap
                let width = scroll.contentSize.width
                widths[buffer.id] = width
                text.textContainer?.containerSize = NSSize(width: wrap ? max(0, width - 2 * text.textContainerInset.width) : CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                if wrap { text.setFrameSize(NSSize(width: width, height: max(text.frame.height, scroll.contentSize.height))) }
            }
            text.typingAttributes = [.font: font, .foregroundColor: colors.text]
            text.configureEditor(autoCloseBrackets: autoCloseBrackets, autoCloseQuotes: autoCloseQuotes,
                                 shape: CursorShape(rawValue: cursorShape) ?? .line,
                                 blinkRate: CursorBlinkRate(rawValue: cursorBlinkRate) ?? .normal)
            if changedStyle || coordinator.scheduledRevisions[buffer.id] != buffer.contentRevision || coordinator.appearances[buffer.id] != text.effectiveAppearance.name.rawValue {
                if let storage = text.textStorage, !text.hasMarkedText() { text.blocks.applySpacing(to: storage) }
                coordinator.scheduleHighlight(text, id: buffer.id, language: buffer.language, font: font, colors: colors, resetStyle: changedStyle || coordinator.appearances[buffer.id] != text.effectiveAppearance.name.rawValue, contentRevision: buffer.contentRevision)
            }
            coordinator.styles[buffer.id] = "\(buffer.language.rawValue)-\(font.fontName)-\(fontSize)-\(wrap)-\(configuration.theme.rawValue)-\(configuration.highContrast)"
            coordinator.updating = false
            if membership != model.membership {
                membership = model.membership
                let valid = Set(model.buffers.map(\.id))
                for (id, task) in coordinator.pending where !valid.contains(id) { task.cancel() }
                coordinator.pending = coordinator.pending.filter { valid.contains($0.key) }
                coordinator.styles = coordinator.styles.filter { valid.contains($0.key) }
                coordinator.scheduledRevisions = coordinator.scheduledRevisions.filter { valid.contains($0.key) }
                coordinator.appearances = coordinator.appearances.filter { valid.contains($0.key) }
                model.editorSessions.retain(valid)
                widths = widths.filter { valid.contains($0.key) }
                largeStyled.formIntersection(valid)
                identities = identities.filter { valid.contains($0.value) }
            }
            if mounting { model.editorSessions.restore(buffer.id) }
            else if let viewport { restoreViewport(viewport, in: text) }
            text.synchronizeCursorAfterLayout()
        }
        func textDidChange(_ notification: Notification) {
            guard model.canEdit, !updating, let text = notification.object as? NSTextView, let id = identities[ObjectIdentifier(text)] else { return }
            model.textChanged(id, text: text.string, blockBreaks: (text as? PlainTextView)?.blocks.breaks ?? [])
            model.editorSessions.contentRevisions[id] = model.buffer(id)?.contentRevision
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard model.canEdit, !updating, let text = notification.object as? NSTextView, let id = identities[ObjectIdentifier(text)] else { return }
            (text.enclosingScrollView as? EditorScrollView)?.numbers?.refresh()
            model.selections[id] = text.selectedRange()
        }
        func scheduleHighlight(_ text: NSTextView, id: UUID, language: Language, font: NSFont, colors: WorkspaceColors = WorkspaceColors(), resetStyle: Bool = false, contentRevision: Int = 0) {
            if scheduledRevisions[id] == contentRevision && !resetStyle { return }
            scheduledRevisions[id] = contentRevision
            pending.removeValue(forKey:id)?.cancel()
            if language == .plainText && !resetStyle { return }
            pending[id] = Task { [weak self, weak text] in
                guard let self, let text else { return }
                defer { if !Task.isCancelled { pending[id] = nil } }
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                guard model.canEdit, !text.hasMarkedText(), let storage = text.textStorage else { return }
                let source = text.string; let range = NSRange(location: 0, length: (source as NSString).length)
                let large = source.utf8.count > SyntaxHighlighter.maximumHighlightBytes
                if large && largeStyled.contains(id) && !resetStyle { return }
                let worker = Task.detached(priority:.utility) { SyntaxHighlighter.tokens(in: source, language: language) }
                let tokens = await withTaskCancellationHandler(operation:{ await worker.value }, onCancel:{ worker.cancel() })
                guard !Task.isCancelled, model.canEdit, model.buffer(id)?.contentRevision == contentRevision,
                      model.buffer(id)?.language == language, !text.hasMarkedText(),
                      text.string.utf8.elementsEqual(source.utf8) else { return }
                let viewport = text.enclosingScrollView?.contentView.bounds.origin
                let editor = text as? PlainTextView
                let keepInsertionPointVisible = editor?.insertionPointIsInView == true
                let selections = text.selectedRanges
                storage.beginEditing()
                storage.addAttributes([.font: font, .foregroundColor: colors.text], range: range)
                var palette: [SyntaxToken.Kind:NSColor] = [:]
                for token in tokens {
                    let color = palette[token.kind] ?? colors.syntax(token.kind)
                    palette[token.kind] = color
                    storage.addAttribute(.foregroundColor, value: color, range: token.range)
                }
                storage.endEditing(); appearances[id] = text.effectiveAppearance.name.rawValue
                if text.selectedRanges != selections { text.selectedRanges = selections }
                // Font layout can move the insertion line even when selection offsets stay the same.
                if keepInsertionPointVisible {
                    editor?.revealInsertionPointAfterLayout()
                } else {
                    if let viewport { restoreViewport(viewport, in: text) }
                    editor?.synchronizeCursorAfterLayout()
                }
                if large { largeStyled.insert(id) } else { largeStyled.remove(id) }
            }
        }
        private func restoreViewport(_ point: NSPoint, in text: NSTextView) {
            guard let scroll = text.enclosingScrollView else { return }
            if let container = text.textContainer {
                text.layoutManager?.ensureLayout(forBoundingRect: NSRect(origin: point, size: scroll.contentSize), in: container)
            }
            scroll.contentView.scroll(to: point); scroll.reflectScrolledClipView(scroll.contentView)
        }
        static func color(_ kind: SyntaxToken.Kind) -> NSColor { WorkspaceColors().syntax(kind) }
    }
}

struct MarkdownPreview: View {
    let text: String
    @AppStorage("appearance") private var appearance = "System"
    @Environment(\.colorSchemeContrast) private var contrast
    private var colors: WorkspaceColors { WorkspaceColors(theme: .saved(appearance), highContrast: contrast == .increased) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("PREVIEW").font(.caption).foregroundStyle(colors.secondary)
                if text.utf8.count > SyntaxHighlighter.maximumHighlightBytes {
                    Text("Preview is paused for this large buffer. Markdown source remains fully editable.").foregroundStyle(colors.secondary)
                } else {
                    RenderedMarkdown(text: text)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24).textSelection(.enabled)
        }.foregroundStyle(colors.primary).background { if colors.usesPreset { Color(nsColor: colors.editor) } else { Rectangle().fill(.background) } }.accessibilityLabel("Text-only Markdown preview")
            .environment(\.openURL, markdownOpenURL)
    }
}

struct RenderedMarkdown: View {
    let text: String
    @State private var blocks: [MarkdownBlock] = []
    var body: some View {
        MarkdownBlocksView(blocks: blocks)
            .task(id: text) {
                let source = text
                let worker = Task.detached(priority:.userInitiated) { MarkdownDocument.parse(source) }
                let result = await withTaskCancellationHandler(operation:{ await worker.value }, onCancel:{ worker.cancel() })
                if !Task.isCancelled { blocks = result }
            }
    }
}
