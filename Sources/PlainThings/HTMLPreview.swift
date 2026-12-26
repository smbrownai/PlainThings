import PlainThingsCore
import SwiftUI
import WebKit

func allowsMarkdownLink(_ url: URL) -> Bool {
    ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "")
}

@MainActor let markdownOpenURL = OpenURLAction { url in
    allowsMarkdownLink(url) ? .systemAction : .handled
}

/// Only app-supplied HTML at about:blank may occupy the preview's main frame.
struct PreviewNavigation: WebPage.NavigationDeciding {
    func decidePolicy(for action: WebPage.NavigationAction,
                      preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        preferences.allowsContentJavaScript = false
        guard action.target?.isMainFrame == true, action.navigationType == .other,
              !action.shouldPerformDownload, action.request.url?.absoluteString == "about:blank"
        else { return .cancel }
        return .allow
    }
}

struct HTMLPreview: View {
    let text: String
    @State private var page: WebPage?
    @State private var failure: String?

    static func configuration() -> WebPage.Configuration {
        var config = WebPage.Configuration()
        config.websiteDataStore = .nonPersistent()
        config.defaultNavigationPreferences.allowsContentJavaScript = false
        config.loadsSubresources = false
        config.allowsAirPlayForMediaPlayback = false
        return config
    }

    var body: some View {
        Group {
            if let failure {
                Text(failure).foregroundStyle(.secondary)
            } else if let page {
                WebView(page)
                    .webViewLinkPreviews(.disabled)
                    .webViewBackForwardNavigationGestures(.disabled)
                    #if os(macOS)
                    .webViewContextMenu { _ in EmptyView() }
                    #endif
            } else {
                ProgressView()
            }
        }
        .task(id: text) {
            if page != nil {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            let source = text
            let worker = Task.detached(priority: .userInitiated) { try HTMLPreviewDocument.render(source) }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            guard case .success(let html) = result else {
                failure = "Unable to render this HTML."
                page = nil
                return
            }
            failure = nil
            let preview = page ?? WebPage(configuration: Self.configuration(), navigationDecider: PreviewNavigation())
            page = preview
            Self.load(html, in: preview)
        }
    }

    @discardableResult
    static func load(_ text: String, in preview: WebPage) -> some AsyncSequence<WebPage.NavigationEvent, any Error> {
        // A response header applies before any markup, including complete HTML documents.
        let url = URL(string: "about:blank")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Content-Type": "text/html; charset=utf-8",
            "Content-Security-Policy": "sandbox; default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'",
            "X-DNS-Prefetch-Control": "off"
        ])!
        return preview.load(simulatedRequest: URLRequest(url: url), response: response, responseData: Data(text.utf8))
    }
}
