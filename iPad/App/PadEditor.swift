import PlainThingsCore
import SwiftUI

// Each buffer owns its text view, undo stack, selection and scroll position.
@MainActor final class EditorSessions {
  var views: [UUID: UITextView] = [:]
}

struct PadEditor: UIViewRepresentable {
  @AppStorage("checkSpelling") private var checkSpelling = false
  @AppStorage("showLineNumbers") private var showLineNumbers = false
  let sessions: EditorSessions
  let note: NoteBuffer
  let theme: ColorTheme
  var width: EditorWidth = .full
  let pairs: Bool
  let quotes: Bool
  let block: Bool
  let underline: Bool
  let wrap: Bool
  @Environment(\.colorSchemeContrast) private var contrast
  var palette: ImportedPalette? { contrast == .increased ? nil : theme.palette }
  let font: UIFont
  let changed: (String, [Int]) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> UITextView {
    let view: UITextView
    if let existing = sessions.views[note.id] {
      view = existing
    } else {
      view = PairTextView(frame: .zero, textContainer: nil)
      view.accessibilityIdentifier = "editor"
      view.accessibilityLabel = "Buffer editor"
      view.backgroundColor = .clear
      view.autocorrectionType = .no
      view.autocapitalizationType = .none
      view.smartDashesType = .no
      view.smartQuotesType = .no
      view.smartInsertDeleteType = .no
      view.keyboardDismissMode = .interactive
      view.isFindInteractionEnabled = true
      view.font = font
      view.text = note.text
      sessions.views[note.id] = view
    }
    if let editor = view as? PairTextView {
      editor.blocks.attach(editor.textStorage, manager: editor.undoManager)
      editor.blocks.set(note.blockBreaks ?? [])
      editor.blocks.invalidate = { [weak editor] in editor?.setNeedsLayout() }
      editor.blocks.historyChanged = { [weak editor] in
        if let editor { editor.delegate?.textViewDidChange?(editor) }
      }
    }
    view.delegate = context.coordinator
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    let spelling: UITextSpellCheckingType = checkSpelling ? .yes : .no
    if view.spellCheckingType != spelling {
      view.spellCheckingType = spelling
      if view.isFirstResponder { view.reloadInputViews() }
    }
    let coordinator = context.coordinator
    let colors = palette
    if let editor = view as? PairTextView {
      editor.configureNumbers(showLineNumbers, font: font, palette: colors, highContrast: contrast == .increased)
      editor.editorWidth = width
      editor.pairing = pairs
      editor.quoting = quotes
      editor.block = block
      editor.underline = underline
      editor.setWrapping(wrap)
    }
    view.backgroundColor = colors?.background.color ?? .systemBackground
    view.tintColor = colors?.cursor.color
    let recolor = coordinator.parent.theme != theme || coordinator.parent.contrast != contrast
    coordinator.updateHighlight(view, editor: self, palette: colors, recolor: recolor)
  }

  static func dismantleUIView(_ view: UITextView, coordinator: Coordinator) {
    coordinator.work?.cancel()
    view.delegate = nil
  }

  @MainActor final class Coordinator: NSObject, UITextViewDelegate {
    var parent: PadEditor
    var revision: Int?
    private var baseApplied = false
    var work: Task<Void, Never>?
    init(_ parent: PadEditor) { self.parent = parent }

    func textViewDidChangeSelection(_ view: UITextView) {
      (view as? PairTextView)?.numbers?.refresh()
    }

    func textViewDidChange(_ view: UITextView) {
      work?.cancel()
      parent.changed(view.text, (view as? PairTextView)?.blocks.breaks ?? [])
    }

    func updateHighlight(_ view: UITextView, editor: PadEditor, palette: ImportedPalette?, recolor: Bool) {
      let reset = recolor || parent.font != editor.font || parent.note.language != editor.note.language
      parent = editor
      guard reset || revision != editor.note.contentRevision else { return }
      work?.cancel()
      work = nil
      if reset { baseApplied = false; revision = nil }
      guard view.markedTextRange == nil else { return }
      (view as? PairTextView)?.blocks.applySpacing(to: view.textStorage)
      revision = parent.note.contentRevision
      let source = parent.note.text
      let language = parent.note.language
      let base: [NSAttributedString.Key: Any] = [
        .font: parent.font, .foregroundColor: palette?.foreground.color ?? UIColor.label,
      ]
      view.typingAttributes = base
      // Only skip after a completed base pass. Cancelled work may have left syntax colors.
      let baseOnly = language == .plainText || language.delimiter != nil
        || source.utf8.count > SyntaxHighlighter.maximumHighlightBytes
      if baseOnly && baseApplied { return }
      baseApplied = false
      work = Task { [weak self, weak view] in
        do { try await Task.sleep(for: .milliseconds(85)) } catch { return }
        let worker = Task.detached(priority: .userInitiated) {
          SyntaxHighlighter.tokens(in: source, language: language)
        }
        let tokens = await withTaskCancellationHandler {
          await worker.value
        } onCancel: {
          worker.cancel()
        }
        guard !Task.isCancelled, let view, view.markedTextRange == nil,
          view.text.utf16.elementsEqual(source.utf16)
        else { return }
        let storage = view.textStorage
        storage.beginEditing()
        storage.addAttributes(base, range: NSRange(location: 0, length: storage.length))
        for token in tokens {
          let color: UIColor =
            switch token.kind {
            case .comment: .secondaryLabel
            case .keyword: .systemPurple
            case .number: .systemIndigo
            case .heading, .link: .systemBlue
            case .string, .code: .systemBrown
            }
          storage.addAttribute(
            .foregroundColor, value: palette?.syntax(token.kind).color ?? color, range: token.range)
        }
        storage.endEditing()
        self?.baseApplied = baseOnly
        view.typingAttributes = base
      }
    }
  }
}

final class PairTextView: UITextView {
  let blocks = EditorBlocks()
  private let blockTint = CAShapeLayer()
  private let blockRules = CAShapeLayer()

  override func didMoveToWindow() {
    super.didMoveToWindow()
    blocks.attach(textStorage, manager: undoManager)
  }

  func newBlock() {
    guard isEditable, markedTextRange == nil else { return }
    becomeFirstResponder()
    let end = NSMaxRange(blocks.activeRange(selectedRange, length: textStorage.length))
    blocks.replacement = blocks.insertingBlock(at: end)
    defer { blocks.replacement = nil }
    selectedRange = NSRange(location: end, length: 0)
    super.insertText("\n")
    scrollRangeToVisible(selectedRange)
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(selectAll(_:)), isSelectable, !blocks.breaks.isEmpty { return true }
    return super.canPerformAction(action, withSender: sender)
  }

  override func selectAll(_ sender: Any?) {
    if let range = blocks.selectionForSelectAll(selectedRange, length: textStorage.length) {
      selectedRange = range
    } else { super.selectAll(sender) }
  }

  private var dividerColor = UIColor.systemBlue

  private func layoutDividers() {
    guard !blocks.breaks.isEmpty else {
      blockTint.removeFromSuperlayer()
      blockRules.removeFromSuperlayer()
      return
    }
    let area = bounds.insetBy(dx: textContainerInset.left, dy: 0)
    let first = closestPosition(to: CGPoint(x: area.minX, y: area.minY)) ?? beginningOfDocument
    let last = closestPosition(to: CGPoint(x: area.maxX, y: area.maxY + EditorBlocks.gap)) ?? endOfDocument
    let bands = CGMutablePath()
    let rules = CGMutablePath()
    blocks.decorations(in: area, firstOffset: offset(from: beginningOfDocument, to: first),
                       lastOffset: offset(from: beginningOfDocument, to: last), nextLineTop: { offset in
      guard let position = self.position(from: self.beginningOfDocument, offset: offset) else { return nil }
      return self.lineCaret(at: position).minY
    }, drawTint: { bands.addRect($0) }, drawRule: { rules.addRect($0) })
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if blockTint.superlayer == nil {
      layer.insertSublayer(blockTint, at: 0)
      layer.addSublayer(blockRules)
    }
    let color = dividerColor.resolvedColor(with: traitCollection)
    blockTint.fillColor = color.withAlphaComponent(EditorBlocks.tintOpacity).cgColor
    blockTint.path = bands
    blockRules.fillColor = color.cgColor
    blockRules.path = rules
    CATransaction.commit()
  }

  private(set) var numbers: LineNumberView?

  func configureNumbers(_ enabled: Bool, font: UIFont, palette: ImportedPalette?, highContrast: Bool) {
    let accent = palette.map { $0.accent.readable(on: $0.background, minimum: 3).color } ?? UIColor.systemBlue
    if !dividerColor.isEqual(accent) {
      dividerColor = accent
      setNeedsLayout()
    }
    guard enabled else {
      if let numbers {
        numbers.removeFromSuperview()
        self.numbers = nil
        setNeedsLayout()
      }
      return
    }
    let gutter = numbers ?? LineNumberView(frame: .zero)
    gutter.configure(storage: textStorage, font: font, text: palette?.foreground.color ?? .label,
                     highlight: accent, background: palette?.background.color ?? .systemBackground,
                     highContrast: highContrast)
    if numbers == nil {
      numbers = gutter
      addSubview(gutter)
      setNeedsLayout()
    }
  }

  func lineCaret(at position: UITextPosition) -> CGRect { super.caretRect(for: position) }

  var editorWidth: EditorWidth = .full {
    didSet { if editorWidth != oldValue { setNeedsLayout() } }
  }

  // UIKit updates contentSize again when querying the caret or scrolling a selection.
  private var unwrappedWidth: CGFloat?
  override var contentSize: CGSize {
    get { super.contentSize }
    set { super.contentSize = CGSize(width: unwrappedWidth ?? newValue.width, height: newValue.height) }
  }

  func setWrapping(_ wrap: Bool) {
    guard textContainer.widthTracksTextView != wrap else { return }
    unwrappedWidth = nil
    textContainer.widthTracksTextView = wrap
    if wrap {
      textContainer.size.width = max(0, bounds.width - textContainerInset.left - textContainerInset.right)
      contentOffset.x = 0
    } else {
      textContainer.size.width = .greatestFiniteMagnitude
    }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    let margin: CGFloat = 19
    let column = margin + editorWidth.extraMargin(
      windowWidth: window?.bounds.width ?? bounds.width, available: bounds.width,
      normalMargin: margin + textContainer.lineFragmentPadding)
    let inset = max(column, numbers?.gutterWidth ?? 0)
    let target = UIEdgeInsets(top: 20, left: inset, bottom: 36, right: inset)
    if textContainerInset != target { textContainerInset = target }
    super.layoutSubviews()
    layoutDividers()
    if let numbers {
      numbers.frame = CGRect(x: max(bounds.minX, inset - numbers.gutterWidth), y: bounds.minY,
                             width: numbers.gutterWidth, height: bounds.height)
      numbers.refresh()
    }
    // UITextView can keep its scroll area at viewport width even for unwrapped lines.
    if !textContainer.widthTracksTextView {
      let used: CGRect
      if let manager = textLayoutManager {
        manager.ensureLayout(for: bounds)
        used = manager.usageBoundsForTextContainer
      } else {
        layoutManager.ensureLayout(for: textContainer)
        used = layoutManager.usedRect(for: textContainer)
      }
      let width = max(bounds.width, ceil(used.maxX + 2 * inset + textContainer.lineFragmentPadding))
      unwrappedWidth = width
      if contentSize.width != width { contentSize.width = width }
    }
  }

  var pairing = true
  var quoting = true
  var block = false
  var underline = false
  override func caretRect(for position: UITextPosition) -> CGRect {
    var rect = super.caretRect(for: position)
    if (block || underline) && markedTextRange == nil && !rect.isEmpty {
      rect.size.width =
        ("M" as NSString).size(withAttributes: [
          .font: font ?? UIFont.preferredFont(forTextStyle: .body)
        ]).width
      if underline {
        rect.origin.y = rect.maxY - 2
        rect.size.height = 2
      }
    }
    return rect
  }
  private var pasting = false
  private static let pairs = ["(": ")", "[": "]", "{": "}", "\"": "\"", "'": "'"]
  override func paste(_ sender: Any?) {
    pasting = true
    defer { pasting = false }
    super.paste(sender)
  }
  override func insertText(_ input: String) {
    let quote = input == "\"" || input == "'"
    guard quote ? quoting : pairing, !pasting, markedTextRange == nil, let range = selectedTextRange
    else {
      super.insertText(input)
      return
    }
    let position = selectedRange
    guard position.location != NSNotFound, NSMaxRange(position) <= textStorage.length else {
      super.insertText(input)
      return
    }
    if quote {
      let source = text as NSString
      var start = position.location
      while start > 0 && source.character(at: start - 1) == 92 { start -= 1 }
      if (position.location - start) % 2 == 1 {
        super.insertText(input)
        return
      }
    }
    if position.length == 0, Self.pairs.values.contains(input),
      position.location < textStorage.length,
      (text as NSString).substring(with: NSRange(location: position.location, length: 1)) == input
    {
      selectedRange = NSRange(location: position.location + 1, length: 0)
    } else if let close = Self.pairs[input] {
      if quote && position.length == 0 && position.location > 0 {
        let before = (text as NSString).substring(
          with: NSRange(location: position.location - 1, length: 1))
        if before == "_" || before.rangeOfCharacter(from: .alphanumerics) != nil {
          super.insertText(input)
          return
        }
      }
      let inner = text(in: range) ?? ""
      super.insertText(input + inner + close)
      selectedRange = NSRange(location: position.location + 1, length: position.length)
    } else {
      super.insertText(input)
    }
  }
  override func deleteBackward() {
    let i = selectedRange.location
    if pairing || quoting, markedTextRange == nil, selectedRange.length == 0, i > 0,
      i < textStorage.length
    {
      let s = text as NSString
      let previous = s.substring(with: NSRange(location: i - 1, length: 1))
      if previous == "'" || previous == "\"" ? quoting : pairing,
        Self.pairs[previous] == s.substring(with: NSRange(location: i, length: 1))
      {
        selectedRange = NSRange(location: i - 1, length: 2)
      }
    }
    super.deleteBackward()
  }
}
