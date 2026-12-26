import AppKit
import WebKit
import XCTest
@testable import PlainThings

@MainActor final class HTMLPreviewTests: XCTestCase {
    private struct ResourceProbe: URLSchemeHandler {
        func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, Error> {
            XCTFail("Unexpected resource request: \(request.url?.absoluteString ?? "")")
            return AsyncThrowingStream { $0.finish(throwing: URLError(.cancelled)) }
        }
    }

    func testLocalMarkupRendersWithoutContentScriptsOrResourceLoads() async throws {
        _ = NSApplication.shared
        var configuration = HTMLPreview.configuration()
        XCTAssertFalse(configuration.defaultNavigationPreferences.allowsContentJavaScript)
        XCTAssertFalse(configuration.loadsSubresources)
        XCTAssertFalse(configuration.websiteDataStore.isPersistent)
        configuration.urlSchemeHandlers[try XCTUnwrap(URLScheme("preview-probe"))] = ResourceProbe()
        let page = WebPage(configuration: configuration, navigationDecider: PreviewNavigation())
        let html = """
            <!doctype html><title>Local preview</title><h1>Heading</h1>
            <script>document.title = 'Script executed'</script>
            <link rel="stylesheet" href="preview-probe://fixture/theme.css">
            <img src="preview-probe://fixture/image.png">
            """
        for try await _ in HTMLPreview.load(html, in: page) {}
        XCTAssertEqual(page.title, "Local preview")
        XCTAssertEqual(page.url?.absoluteString, "about:blank")
    }
}
