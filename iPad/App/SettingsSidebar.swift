import PlainThingsCore
import SwiftUI

enum SettingsPage: String, CaseIterable {
  case root = "Settings"
  case general = "General"
  case appearance = "Appearance"
  case editor = "Editor"
  case connections = "Connections"
  case storage = "Storage"

  var icon: String {
    switch self {
    case .root, .general: "gearshape"
    case .appearance: "sun.max"
    case .editor: "text.cursor"
    case .connections: "key"
    case .storage: "internaldrive"
    }
  }
}

struct SettingsSidebar: View {
  let library: Library
  let page: SettingsPage
  @AppStorage("checkSpelling") private var checkSpelling = false
  @AppStorage("showLineNumbers") private var showLineNumbers = false
  @AppStorage("resumeBuffer") private var resume = true
  @AppStorage(SidebarOrder.preferenceKey) private var sidebarOrder = SidebarOrder.createdAscending
  @AppStorage("showSidebar") private var sidebar = true
  @AppStorage("showPins") private var pins = true
  @AppStorage("theme") private var theme = ColorTheme.system
  @AppStorage(EditorWidth.preferenceKey) private var width = EditorWidth.full
  @AppStorage("typeface") private var typeface = EditorFontChoice.jetBrainsMono.rawValue
  @AppStorage("pointSize") private var size = 17
  @AppStorage("pairs") private var pairs = true
  @AppStorage("quotes") private var quotes = true
  @AppStorage("wrapLines") private var wrap = true
  @AppStorage("blockCursor") private var block = false
  @AppStorage("underlineCursor") private var underline = false

  private enum Shape: String, CaseIterable { case line = "Line", block = "Block", underline = "Underline" }

  var body: some View {
    Group {
      switch page {
      case .root:
        List {
          ForEach(SettingsPage.allCases.dropFirst(), id: \.self) { item in
            Button {
              library.settings = item
            } label: {
              HStack {
                Label {
                  Text(item.rawValue).foregroundStyle(.primary)
                } icon: {
                  Image(systemName: item.icon).foregroundStyle(.tint)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.rawValue)
          }
        }.listStyle(.insetGrouped)
      case .general:
        Form {
          Section("On launch") { Toggle("Reopen last buffer", isOn: $resume) }
          Section("Keyboard shortcuts") {
            LabeledContent("New Buffer", value: "⌘N")
            LabeledContent("New Block", value: "⇧⌘B")
            LabeledContent("Select Block or Buffer", value: "⇧⌘A")
            LabeledContent("Switch Buffer", value: "⌘P")
            LabeledContent("Save Now", value: "⌘S")
            LabeledContent("Settings", value: "⌘,")
          }
        }
      case .appearance: appearance
      case .editor: editor
      case .connections: ConnectionsView(library: library)
      case .storage: StorageView(library: library)
      }
    }
    .navigationTitle(page.rawValue)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if page != .root {
        ToolbarItem(placement: .topBarLeading) {
          Button("Back to Settings", systemImage: "chevron.left") { library.settings = .root }
        }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button("Done", systemImage: "checkmark") { library.settings = nil }
      }
    }
  }

  private var appearance: some View {
    Form {
      Section("Color theme") {
        Picker("Theme", selection: $theme) {
          ForEach([ColorTheme.system, .light, .dark], id: \.self) { Text($0.rawValue) }
        }.pickerStyle(.segmented)
        Picker("Color preset", selection: $theme) {
          ForEach(ColorTheme.allCases) { Text($0.rawValue).tag($0) }
        }
      }
      Section("Layout") {
        LabeledContent("Text width") {
          Picker("", selection: $width) {
            ForEach(EditorWidth.allCases, id: \.self) { Text($0.label) }
          }
          .labelsHidden().pickerStyle(.menu)
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
        VStack(alignment: .leading, spacing: 4) {
          Text("Sidebar order")
          Picker("Sidebar order", selection: $sidebarOrder) {
            ForEach(SidebarOrder.allCases, id: \.self) { Text($0.label) }
          }
          .labelsHidden().pickerStyle(.menu)
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
        Toggle("Show buffer sidebar", isOn: $sidebar)
        Toggle("Show quick-access bar", isOn: $pins)
      }
    }
  }

  private var editor: some View {
    Form {
      Section("Text") {
        Picker("Font", selection: Binding(
          get: { EditorFontChoice.saved(typeface) }, set: { typeface = $0.rawValue }
        )) {
          ForEach(EditorFontChoice.choices) { face in
            Text(face.title).tag(face)
          }
        }
        .onAppear { EditorFont.refresh() }
        if EditorFontChoice.matching(typeface) == nil {
          Text("The saved font is unavailable. Buffers use JetBrains Mono until it is available.")
            .font(.footnote).foregroundStyle(.secondary)
        }
        Stepper("Size · \(size) pt", value: $size, in: 11...32)
        Text("The quick brown fox\n0123456789  { [ ] }")
          .font(Font(EditorFont.font(size: CGFloat(size), choice: .saved(typeface))))
        Toggle("Show line numbers", isOn: $showLineNumbers)
        Toggle("Wrap long lines", isOn: $wrap)
      }
      Section("Typing") {
        Toggle("Check spelling as you type", isOn: $checkSpelling)
        Toggle("Auto-close brackets", isOn: $pairs)
        Toggle("Auto-close quotation marks", isOn: $quotes)
        Picker("Cursor shape", selection: Binding(
          get: { underline ? Shape.underline : block ? .block : .line },
          set: { block = $0 == .block; underline = $0 == .underline }
        )) {
          ForEach(Shape.allCases, id: \.self) { Text($0.rawValue) }
        }
      }
    }
  }
}
