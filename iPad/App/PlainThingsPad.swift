import PlainThingsCore
import SwiftUI

@main
struct PlainThingsPad: App {
  @State private var library = Library()

  var body: some Scene {
    WindowGroup { Root(library: library).defaultAppStorage(library.defaults) }
      .commands {
        CommandGroup(after: .pasteboard) {
          Button("Select Block or Buffer") { library.selectEditorBlock() }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(!library.canSelectBlock)
        }
        CommandGroup(after: .newItem) {
          Button("New Block") {
            guard let id = library.selection else { return }
            (library.sessions.views[id] as? PairTextView)?.newBlock()
          }
          .keyboardShortcut("b", modifiers: [.command, .shift])
          .disabled(!library.ready || library.busy || library.closing || library.locked
                    || library.settings != nil || library.panel != nil)
        }
        // Keep navigation registered while the selected editor is being replaced.
        CommandGroup(after: .sidebar) {
          Group {
            Button("Previous Buffer") { library.cycle(-1) }
              .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("Next Buffer") { library.cycle(1) }
              .keyboardShortcut("]", modifiers: [.command, .shift])
          }
          .disabled(!library.ready || library.busy || library.closing || library.locked
                    || library.panel != nil || library.notes.count < 2)
        }
      }
  }
}

struct Root: View {
  let library: Library
  @Environment(\.scenePhase) private var phase
  @State private var cover = PrivacyCover()
  var body: some View {
    Group {
      if library.locked || library.closing {
        UnlockView(library: library)
      } else if library.ready {
        Workspace(library: library)
      } else {
        ProgressView("Opening buffers…")
      }
    }
    .task { await library.open() }
    .driveChecks(library)
    .onChange(of: phase) { _, next in
      library.backgrounded = next == .background
      if next == .active {
        cover.hide()
        return
      }
      cover.show()
      let task = UIApplication.shared.beginBackgroundTask(withName: "Protect buffers")
      Task {
        if next == .background {
          library.drive.cancel()
          if ChatGPTSession.shared.signingIn { ChatGPTSession.shared.cancelSignIn() }
          library.work?.cancel()
          if library.header != nil { await library.lock() } else { await library.flush() }
        } else {
          await library.flush()
        }
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
      }
    }
    .alert(
      "Plain Things",
      isPresented: Binding(
        get: { library.notice != nil && library.panel == nil },
        set: { if !$0 { library.notice = nil } })
    ) {
      Button("OK") { library.notice = nil }
    } message: {
      Text(library.notice ?? "")
    }
  }
}

struct Workspace: View {
  let library: Library
  @State private var importing = false
  @State private var exporting = false
  @State private var deleting = false
  @State private var search = ""
  @AppStorage("quotes") private var quotes = true
  @AppStorage("showPins") private var showPins = true
  @AppStorage("blockCursor") private var blockCursor = false
  @AppStorage("pairs") private var pairs = true
  @State private var matches = Set<UUID>()
  @AppStorage("groupBuffersByHashtag") private var grouped = false
  @State private var column = NavigationSplitViewColumn.detail
  @State private var title = ""
  @State private var renaming = false
  @State private var visibility = NavigationSplitViewVisibility.automatic
  @AppStorage(SidebarOrder.preferenceKey) private var sidebarOrder = SidebarOrder.createdAscending
  @AppStorage("showSidebar") private var showSidebar = true
  @AppStorage("wrapLines") private var wrapLines = true
  @AppStorage("underlineCursor") private var underlineCursor = false
  @AppStorage(EditorWidth.preferenceKey) private var editorWidth = EditorWidth.full
  @AppStorage("theme") private var theme = ColorTheme.system
  @AppStorage("typeface") private var typeface = EditorFontChoice.jetBrainsMono.rawValue
  @AppStorage("pointSize") private var size = 17

  private func sidebarLabel(_ note: NoteBuffer, pinned: Bool) -> some View {
    Label {
      VStack(alignment: .leading, spacing: 4) {
        Text(note.title).lineLimit(1)
        Text(note.sidebarDetail).font(.caption).foregroundStyle(.secondary)
      }
    } icon: {
      Image(
        systemName: pinned ? "pin.fill" : note.language == .plainText
          ? "doc.text" : "chevron.left.forwardslash.chevron.right")
    }
  }

  var body: some View {
    @Bindable var library = library
    NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
      Group {
        if let page = library.settings {
          SettingsSidebar(library: library, page: page)
        } else {
          let visible = search.isEmpty ? library.notes : library.notes.filter { matches.contains($0.id) }
          let rows = sidebarOrder.rows(visible, pins: library.pins, grouped: grouped)
          List(selection: $library.selection) {
            Toggle("Group by Hashtag", isOn: $grouped)
            TagFilterSuggestions(search: $search, notes: library.notes)
            if !rows.pinned.isEmpty {
              Section("Pinned") {
                ForEach(rows.pinned) { note in
                  NavigationLink(value: note.id) { sidebarLabel(note, pinned: true) }
                    .contextMenu { Button("Unpin") { library.togglePin(note.id) } }
                }
              }
            }
            if grouped {
              ForEach(BufferHashtags.groups(in: rows.others)) { group in
                TagSidebarSection(title: group.title) {
                  ForEach(group.notes) { note in
                    NavigationLink(value: note.id) { sidebarLabel(note, pinned: false) }
                  }
                }
              }
            } else {
              Section("Buffers") {
                ForEach(rows.others) { note in
                  NavigationLink(value: note.id) { sidebarLabel(note, pinned: false) }
                }
              }
            }
          }
          .bufferSearch(library, query: $search, matches: $matches)
          .searchable(text: $search, prompt: "Search buffers")
          .onChange(of: library.selection) { _, id in if id != nil && BufferFilter(search).tags.isEmpty { search = "" } }
          .navigationTitle("Plain Things")
          .toolbar {
            Button("Settings", systemImage: "gearshape") { library.openSettings() }
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 300, ideal: 350, max: 440)
    } detail: {
      if let note = library.current {
        PadEditor(
          sessions: library.sessions, note: note, theme: theme, width: editorWidth, pairs: pairs, quotes: quotes,
          block: blockCursor, underline: underlineCursor, wrap: wrapLines,
          font: EditorFont.font(size: CGFloat(size), choice: .saved(typeface))
        ) { text, breaks in
          guard let current = library.notes.first(where: { $0.id == note.id }),
                !current.text.utf8.elementsEqual(text.utf8) || (current.blockBreaks ?? []) != breaks else { return }
          library.edit(note.id, content: true) { $0.text = text; $0.setBlockBreaks(breaks) }
        }
        .id(note.id)
        .safeAreaInset(edge: .top, spacing: 0) {
          VStack(alignment: .leading, spacing: 0) {
            if showPins { QuickAccess(library: library) }
            HStack {
              Text(note.title).font(.headline).lineLimit(1)
                .accessibilityIdentifier("activeBufferTitle")
              BufferTagControls(note: note, notes: library.notes) { tags in
                library.edit(note.id) { $0.setHashtags(tags) }
              } filter: { tag in
                search = "#" + tag + " "
                showSidebar = true
                visibility = .all
                column = .sidebar
              }.id(note.id)
              Spacer(minLength: 4)
              Picker(
                "Language",
                selection: Binding(
                  get: { note.language },
                  set: { language in
                    library.edit(note.id) { $0.language = language }
                  })
              ) {
                ForEach(Language.allCases) { Text($0.rawValue).tag($0) }
              }
              .pickerStyle(.menu)
              .accessibilityIdentifier("languagePicker")
              .labelsHidden()
            }.controlSize(.small).padding(.horizontal, 12).padding(.vertical, 2)
          }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItemGroup(placement: .topBarTrailing) {
            Button("New Buffer", systemImage: "square.and.pencil", action: create)
              .keyboardShortcut("n")
            Button("New Block", systemImage: "rectangle.split.1x2") {
              (library.sessions.views[note.id] as? PairTextView)?.newBlock()
            }
            Button("Switch Buffer", systemImage: "rectangle.stack") { library.panel = .switcher }
            Button("Assistant", systemImage: "sparkles") { library.panel = .assistant }
            Menu("Buffer Options", systemImage: "ellipsis") {
              if library.canSelectBlock {
                Button("Select Block or Buffer") { library.selectEditorBlock() }
              }
              Button("Rename", systemImage: "pencil") {
                title = note.title
                renaming = true
              }
              Button(library.pins.contains(note.id) ? "Unpin" : "Pin", systemImage: "pin") {
                library.togglePin(note.id)
              }
              Button("Duplicate", systemImage: "plus.square.on.square") {
                library.add(
                  NoteBuffer(title: note.title + " copy", text: note.text, language: note.language, blockBreaks: note.blockBreaks, hashtags: note.hashtags))
              }
              Button("Find and Replace", systemImage: "magnifyingglass") {
                library.sessions.views[note.id]?.findInteraction?.presentFindNavigator(
                  showingReplace: true)
              }
              if note.language == .json {
                Button("Format JSON", systemImage: "curlybraces") { library.formatJSON(note) }
              }
              if let title = note.language.previewTitle {
                Button(title, systemImage: "eye") { library.panel = .preview }
              }
              Divider()
              Button("Open / Import", systemImage: "folder") { importing = true }
              Button("Export Text", systemImage: "square.and.arrow.up") { exporting = true }
              Button("GitHub", systemImage: "arrow.up.arrow.down") { library.panel = .github }
              Button("Version History", systemImage: "clock.arrow.circlepath") {
                library.panel = .versions
              }
              Divider()
              if library.header != nil {
                Button("Lock Now", systemImage: "lock") { Task { await library.lock() } }
              }
              Button("Delete", systemImage: "trash", role: .destructive) {
                deleting = true
              }
              Button("Recently Deleted", systemImage: "trash") { library.panel = .trash }

              Divider()
              Button("Save Now") { Task { await library.flush() } }
            }
            .menuOrder(.fixed)
          }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
          PadStatusBar(library: library, note: note, theme: theme)
        }
        .fileExporter(
          isPresented: $exporting, document: TextExport(text: note.text), contentType: TextExport.contentType(for: note.language),
          defaultFilename: note.title + "." + note.language.fileExtension
        ) { result in
          if case .failure(let error) = result { library.notice = error.localizedDescription }
        }
        .confirmationDialog(
          "Move this buffer to Recently Deleted?", isPresented: $deleting, titleVisibility: .visible
        ) {
          Button("Delete", role: .destructive) {
            library.run { try await library.delete(note) }
          }
        }
        .alert("Rename Buffer", isPresented: $renaming) {
          TextField("Title", text: $title)
          Button("Cancel", role: .cancel) {}
          Button("Rename") {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { library.edit(note.id) { $0.title = name } }
          }
        }
      } else if library.ready {
        ContentUnavailableView("Select a Buffer", systemImage: "doc.text")
      } else {
        ProgressView("Opening buffers…")
      }
    }
    .navigationSplitViewStyle(.balanced)
    .onChange(of: library.settings, initial: true) { _, page in
      visibility = page != nil || showSidebar ? .all : .detailOnly
      column = page == nil ? .detail : .sidebar
    }
    .onChange(of: visibility) { _, value in
      if value == .detailOnly {
        showSidebar = false
        library.settings = nil
      } else if value == .all && library.settings == nil {
        showSidebar = true
      }
    }
    // The menu's contents are only mounted while it is open.
    .background {
      HStack {
        Button("Import") { importing = true }.keyboardShortcut("o")
        Button("Export") { exporting = true }.keyboardShortcut("s", modifiers: [.command, .shift])
        Button("Switch") { library.panel = .switcher }.keyboardShortcut("p")
        Button("Lock") { Task { await library.lock() } }.keyboardShortcut(
          "l", modifiers: [.command, .option])
        Button("Format") {
          if let note = library.current, note.language == .json { library.formatJSON(note) }
        }.keyboardShortcut("j", modifiers: [.command, .shift])
        Button("Ask") { library.panel = .assistant }.keyboardShortcut(
          "a", modifiers: [.command, .option])
        Button("Indent") { library.indent(false) }.keyboardShortcut("]")
        Button("Outdent") { library.indent(true) }.keyboardShortcut("[")
        Button("Settings") { library.openSettings() }.keyboardShortcut(",")
        Button("Save Now") { Task { await library.flush() } }.keyboardShortcut("s")
      }
      .frame(width: 0, height: 0)
      .clipped().accessibilityHidden(true).allowsHitTesting(false)
    }
    .preferredColorScheme(theme.scheme)
    .disabled(library.busy)
    .overlay {
      if library.busy && library.panel == nil {
        ProgressView().padding().background(.regularMaterial, in: Capsule())
      }
    }
    .fileImporter(
      isPresented: $importing,
      allowedContentTypes: DocumentImport.allowedContentTypes,
      allowsMultipleSelection: true
    ) { result in
      do { library.importFiles(try result.get()) } catch {
        library.notice = error.localizedDescription
      }
    }
    .dropDestination(for: URL.self) { urls, _ in
      guard !urls.isEmpty, urls.allSatisfy(DocumentImport.supportsDrop) else { return false }
      library.importFiles(urls)
      return true
    }
    .sheet(item: $library.panel) { panel in
      if let note = library.current { ToolPanel(panel: panel, library: library, note: note) }
    }
  }

  private func create() {
    library.create()
    column = .detail
  }
}

private struct PadStatusBar: View {
  let library: Library
  let note: NoteBuffer
  let theme: ColorTheme
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let palette = contrast == .increased ? nil : theme.palette
    // Match the Mac workspace toolbar and its preset colors.
    let chrome = palette?.chrome ?? ThemeRGB(scheme == .dark ? 0x292A2D : 0xF1F2EF)
    let background = contrast == .increased ? UIColor.secondarySystemBackground : chrome.color
    let ink = palette.map { $0.foreground.readable(on: chrome).color } ?? .label
    let caption = palette.map { $0.foreground.mix(chrome, 0.18).readable(on: chrome).color }

    HStack(spacing: 0) {
      Button { library.openSettings() } label: {
        Image(systemName: "gearshape").font(.subheadline)
          .frame(width: 44, height: 32).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .foregroundStyle(Color(uiColor: ink))
      .accessibilityLabel("Settings")
      .accessibilityIdentifier("openSettings")
      Divider().frame(height: 14).padding(.trailing, 12)
      BufferStatus(note: note, dirty: library.dirty.contains(note.id),
                   failed: library.saveFailures.contains(note.id), drive: library.drive)
        .foregroundStyle(caption.map { Color(uiColor: $0) } ?? .secondary)
        .padding(.vertical, 4)
    }
    .padding(.leading, 2)
    .padding(.trailing, 18)
    .overlay(alignment: .top) { Divider() }
    .background(Color(uiColor: background), ignoresSafeAreaEdges: .bottom)
  }
}
