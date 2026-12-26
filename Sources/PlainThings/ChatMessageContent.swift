import SwiftUI
import PlainThingsCore

/// Presentation only. Copy and Apply continue to use the original message text.
struct ChatMessageContent: View {
    let text: String
    var body: some View {
        Group {
            if text.utf8.count < 4096 { MarkdownBlocksView(blocks: MarkdownDocument.parse(text)) }
            else if text.utf8.count <= SyntaxHighlighter.maximumHighlightBytes {
                RenderedMarkdown(text: text)
            } else { Text(text).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .environment(\.openURL, markdownOpenURL)
    }
}
