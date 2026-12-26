import PlainThingsCore
import SwiftUI
import UniformTypeIdentifiers

// Keep the work in the caller's task so cancellation reaches synchronous parsers.
@concurrent private func compute<Value: Sendable>(
  _ operation: @Sendable () throws -> Value
) async -> Result<Value, Error> {
  Result {
    try Task.checkCancellation()
    return try operation()
  }
}

@MainActor func workspaceResult<Value: Sendable>(
  whileCurrent: () -> Bool = { true }, _ operation: @Sendable () throws -> Value
) async throws -> Value {
  guard whileCurrent() else { throw CancellationError() }
  let result = await compute(operation)
  try Task.checkCancellation()
  guard whileCurrent() else { throw CancellationError() }
  return try result.get()
}

struct TextExport: FileDocument {
  static func contentType(for language: Language) -> UTType {
    UTType(filenameExtension: language.fileExtension) ?? .plainText
  }
  static let readableContentTypes = Language.allCases.map { contentType(for: $0) }
  var text: String
  init(text: String) { self.text = text }
  init(configuration: ReadConfiguration) throws {
    text = try TextFiles.decode(configuration.file.regularFileContents ?? Data())
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: Data(text.utf8))
  }
}

enum Panel: String, Identifiable {
  case switcher = "Switch Buffer"
  case quickAccess = "Add to Quick Access"
  case trash = "Recently Deleted"
  case versions = "Version History"
  case preview = "Preview"
  case assistant = "AI Assistance"
  case github = "GitHub"
  var id: String { rawValue }
}

struct ToolPanel: View {
  let panel: Panel
  let library: Library
  let note: NoteBuffer
  @State private var blocks: [MarkdownBlock] = []
  var body: some View {
    NavigationStack {
      Group {
        switch panel {
        case .switcher: Switcher(library: library)
        case .quickAccess: Switcher(library: library, addingToQuickAccess: true)
        case .trash: TrashView(library: library)
        case .versions: VersionsView(library: library, note: note).id(note.id)
        case .preview:
          if let delimiter = note.language.delimiter {
            TablePreview(note: note, delimiter: delimiter).id(note.id)
          } else if note.language == .jsonLines {
            JSONLinesValidation(note: note).id(note.id)
          } else if note.language == .html {
            HTMLPreview(text: note.text).id(note.id)
          } else {
            ScrollView { MarkdownBlocksView(blocks: blocks).padding().textSelection(.enabled) }
              .task(id: note.contentRevision) {
                blocks = []
                let source = note.text
                if let parsed = try? await workspaceResult(whileCurrent: {
                  library.panel == .preview && library.current?.id == note.id
                    && library.current?.contentRevision == note.contentRevision
                }, { MarkdownDocument.parse(source) }) {
                  blocks = parsed
                }
              }
              .id(note.id)
          }
        case .assistant: AssistantView(library: library, note: note)
        case .github: TransferView(library: library, note: note)
        }
      }
      .disabled(library.busy && panel != .assistant)
      .navigationTitle(panel == .preview ? note.language.previewTitle ?? panel.rawValue : panel.rawValue)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if panel == .assistant {
          Button("Close AI panel", systemImage: "xmark") { library.panel = nil }
            .labelStyle(.iconOnly).disabled(library.busy)
        } else if library.busy {
          ProgressView()
          if panel == .assistant || panel == .github {
            Button("Stop") { library.work?.cancel() }
          }
        } else {
          Button("Done") { library.panel = nil }
        }
      }
      .interactiveDismissDisabled(library.busy)
      .alert(
        "Plain Things",
        isPresented: Binding(
          get: { library.notice != nil }, set: { if !$0 { library.notice = nil } })
      ) {
        Button("OK") { library.notice = nil }
      } message: {
        Text(library.notice ?? "")
      }
    }
  }
}

extension Library {
  func importFiles(_ urls: [URL]) {
    run {
      for url in urls {
        let doc = try await workspaceResult { try DocumentImport.read(url) }
        self.add(NoteBuffer(title: doc.title, text: doc.text, language: doc.language))
      }
    }
  }
  func formatJSON(_ note: NoteBuffer) {
    run {
      let text = try await workspaceResult(whileCurrent: { self.current == note }) {
        try JSONFormatter.format(note.text)
      }
      try await self.replace(note, text: text)
    }
  }
}

// Cover presented sheets as well as the editor before the app switcher takes its snapshot.
@MainActor final class PrivacyCover {
  private var screens: [UIView] = []
  func show() {
    hide()
    for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
      for window in scene.windows where !window.isHidden {
        let cover = UIView(frame: window.bounds)
        cover.backgroundColor = .systemBackground
        cover.autoresizingMask = [.flexibleHeight, .flexibleWidth]
        window.addSubview(cover)
        screens.append(cover)
      }
    }
  }
  func hide() {
    screens.forEach { $0.removeFromSuperview() }
    screens.removeAll()
  }
}

struct QuickAccess: View {
  let library: Library
  @State private var position = ScrollPosition()
  @State private var viewport = TabViewport()
  private struct TabViewport: Equatable {
    var offset: CGFloat = 0
    var width: CGFloat = 0
    var contentWidth: CGFloat = 0
    var left: Bool { offset > 1 }
    var right: Bool { offset + width < contentWidth - 1 }
  }
  var body: some View {
    let indexed = Dictionary(uniqueKeysWithValues: library.notes.map { ($0.id, $0) })
    ScrollViewReader { reader in
      HStack(spacing: 0) {
        scrollButton(left: true, visible: viewport.left)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 4) {
            ForEach(library.pins.compactMap { indexed[$0] }) { item in
              Button { library.selection = item.id } label: {
                Text(item.title).lineLimit(1).frame(maxWidth: 190)
                  .font(.subheadline.weight(item.id == library.selection ? .semibold : .regular))
                  .padding(.horizontal, 12).padding(.vertical, 5)
                  .background(item.id == library.selection ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
              }.id(item.id)
                .accessibilityLabel("Open " + item.title)
                .contextMenu {
                  Button("Move Left") { library.movePin(item.id, by: -1) }.disabled(item.id == library.pins.first)
                  Button("Move Right") { library.movePin(item.id, by: 1) }.disabled(item.id == library.pins.last)
                  Button("Unpin") { library.togglePin(item.id) }
                }
            }
            if library.pins.isEmpty {
              Text("Add buffers for quick access").font(.caption).foregroundStyle(.secondary)
            }
          }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: TabViewport.self) { geometry in
          TabViewport(offset: geometry.contentOffset.x + geometry.contentInsets.leading,
                      width: geometry.containerSize.width, contentWidth: geometry.contentSize.width)
        } action: { _, value in viewport = value }
        scrollButton(left: false, visible: viewport.right)
        Button("Add buffer to Quick Access", systemImage: "plus") { library.panel = .quickAccess }
          .labelStyle(.iconOnly).frame(width: 36, height: 36)
      }.buttonStyle(.plain).padding(.horizontal, 4).frame(height: 38).background(.bar)
        .accessibilityLabel("Quick-access bar")
        .onChange(of: library.selection, initial: true) { _, id in
          if let id, library.pins.contains(id) { reader.scrollTo(id) }
        }
    }
  }
  private func scrollButton(left: Bool, visible: Bool) -> some View {
    Button {
      let step = max(100, viewport.width * 0.75)
      let target = min(max(0, viewport.offset + (left ? -step : step)), max(0, viewport.contentWidth - viewport.width))
      withAnimation { position.scrollTo(x: target) }
    } label: {
      Image(systemName: left ? "chevron.left" : "chevron.right").font(.caption.weight(.semibold))
        .frame(width: 30, height: 36)
    }.accessibilityLabel(left ? "Scroll tabs left" : "Scroll tabs right")
      .opacity(visible ? 1 : 0).disabled(!visible).accessibilityHidden(!visible)
  }
}

private struct FilterKey: Equatable {
  let query: String
  let revision: Int
}

extension View {
  func bufferSearch(_ library: Library, query: Binding<String>, matches: Binding<Set<UUID>>,
                    literal: Bool = false) -> some View {
    let key = FilterKey(query: query.wrappedValue, revision: query.wrappedValue.isEmpty ? 0 : library.searchRevision)
    return task(id: key) {
      guard !key.query.isEmpty else { matches.wrappedValue = []; return }
      do {
        try await Task.sleep(for: .milliseconds(140))
        let result = try await BufferFilter(key.query, literal: literal).matchingIDs(in: library.notes)
        guard !Task.isCancelled, key.query == query.wrappedValue, key.revision == library.searchRevision else { return }
        matches.wrappedValue = result
      } catch { /* A later query or library revision replaced this search. */ }
    }
  }
}

private struct Switcher: View {
  let library: Library
  var addingToQuickAccess = false
  @State private var search = ""
  @State private var matches = Set<UUID>()
  var body: some View {
    List(library.notes.filter { search.isEmpty || matches.contains($0.id) }) { note in
      Button {
        if addingToQuickAccess {
          if !library.pins.contains(note.id) { library.togglePin(note.id) }
        } else { library.selection = note.id }
        library.panel = nil
      } label: {
        HStack {
          Text(note.title)
          Spacer()
          if addingToQuickAccess && library.pins.contains(note.id) {
            Label("Already added", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }.bufferSearch(library, query: $search, matches: $matches, literal: true)
      .searchable(text: $search)
  }
}

extension Library {
  var canSelectBlock: Bool {
    ready && !closing && !busy && !locked && settings == nil && panel == nil && current?.blockBreaks != nil
  }

  func selectEditorBlock() {
    guard canSelectBlock, let id = selection, let editor = sessions.views[id] as? PairTextView else { return }
    editor.becomeFirstResponder()
    editor.selectAll(nil)
  }

  func indent(_ outdent: Bool) {
    guard let id = selection, let view = sessions.views[id], view.isFirstResponder,
      view.markedTextRange == nil
    else { return }
    let original = view.text as NSString
    let lines = original.lineRange(for: view.selectedRange)
    let source = original.substring(with: lines)
    let formatted = source.replacingOccurrences(
      of: outdent ? "(?m)^(?:\\t| {1,4})" : "(?m)^", with: outdent ? "" : "    ",
      options: .regularExpression)
    guard let start = view.position(from: view.beginningOfDocument, offset: lines.location),
      let end = view.position(from: start, offset: lines.length),
      let target = view.textRange(from: start, to: end)
    else { return }
    view.replace(target, withText: formatted)
    view.selectedRange = NSRange(location: lines.location, length: formatted.utf16.count)
  }
}
