import PlainThingsCore
import SwiftUI

struct MarkdownBlocksView: View {
  let blocks: [MarkdownBlock]
  #if os(macOS)
  @AppStorage("appearance") private var appearance = "System"
  @Environment(\.colorSchemeContrast) private var contrast
  private var colors: WorkspaceColors { WorkspaceColors(theme: .saved(appearance), highContrast: contrast == .increased) }
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        switch block {
        case .paragraph(let text): inline(text)
        case .heading(let level, let text):
          inline(text).font(.system(size: max(15, 29 - Double(level * 3)), weight: .semibold))
        case .code(let text):
          Text(text).font(.system(.body, design: .monospaced)).fixedSize(
            horizontal: false, vertical: true
          ).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(
            .quaternary, in: RoundedRectangle(cornerRadius: 6))
        case .quote(let nested):
          HStack(alignment: .top) {
            Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3)
            AnyView(MarkdownBlocksView(blocks: nested))
          }
          #if os(macOS)
          .foregroundStyle(colors.secondary)
          #else
          .foregroundStyle(.secondary)
          #endif
          .fixedSize(horizontal: false, vertical: true)
        case .list(let start, let items):
          VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
              HStack(alignment: .top, spacing: 8) {
                Text(start.map { "\($0 + index)." } ?? "•").monospacedDigit().frame(
                  minWidth: 16, alignment: .trailing)
                AnyView(MarkdownBlocksView(blocks: item))
              }
            }
          }.padding(.leading, 8)
        case .divider: Divider()
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
    #if os(iOS)
    .environment(\.openURL, markdownOpenURL)
    #endif
  }
  private func inline(_ text: String) -> some View {
    Text(MarkdownDocument.inlineText(text))
      #if os(macOS)
      .tint(colors.usesPreset ? Color(nsColor: colors.syntax(.link)) : .accentColor)
      #endif
      .fixedSize(horizontal: false, vertical: true)
  }
}
