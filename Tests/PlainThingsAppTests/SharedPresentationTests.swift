import XCTest
import SwiftUI
import PlainThingsCore
#if os(macOS)
import AppKit
@testable import PlainThings
#else
import UIKit
@testable import PlainThingsPad
#endif

@MainActor final class SharedPresentationTests: XCTestCase {
    func testExistingThemeNamesAndNativeColors() throws {
        XCTAssertEqual(ColorTheme.allCases.map(\.rawValue), [
            "System", "Light", "Dark", "Novel", "Man Page", "Homebrew", "Pro", "Ocean", "Red Sands", "Grass"
        ])
        XCTAssertNil(ColorTheme.system.scheme)
        let backgrounds = [0xDFDBC3, 0xFEF49C, 0x000000, 0x000000, 0x2B66C9, 0x8E3527, 0x13773D]
        for (theme, hex) in zip(ColorTheme.allCases.dropFirst(3), backgrounds) {
            let palette = try XCTUnwrap(theme.palette)
            XCTAssertEqual(theme.scheme, theme == .novel || theme == .manPage ? .light : .dark)
            XCTAssertEqual(palette.background.color, ThemeRGB(UInt32(hex)).color)
            for kind in [SyntaxToken.Kind.keyword, .comment, .number, .code, .link, .heading, .string] {
                XCTAssertGreaterThanOrEqual(palette.syntax(kind).contrast(on: palette.background), 4.5)
            }
        }
    }

    func testNestedMarkdownLayoutAndLinks() throws {
        let source = "# Heading\n\n> Quoted\n\n1. First\n2. Second\n\n---\n\n```\ncode\n```\n\n[Site](https://example.org)"
        let blocks = MarkdownDocument.parse(source)
        XCTAssertTrue(blocks.contains(.divider))
        let content = MarkdownBlocksView(blocks: blocks).frame(width: 340)
        #if os(macOS)
        _ = NSApplication.shared
        let height = NSHostingView(rootView: content).fittingSize.height
        #else
        let host = UIHostingController(rootView: content)
        let height = host.sizeThatFits(in: CGSize(width: 340, height: 2000)).height
        #endif
        XCTAssertTrue(height.isFinite && height > 0)
        XCTAssertTrue(allowsMarkdownLink(try XCTUnwrap(URL(string: "https://example.org"))))
        XCTAssertFalse(allowsMarkdownLink(try XCTUnwrap(URL(string: "custom:example"))))
    }
}
