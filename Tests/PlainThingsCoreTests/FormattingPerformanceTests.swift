import XCTest

@testable import PlainThingsCore

final class FormattingPerformanceTests: XCTestCase {
    func testWindowsJSONEscapesNumbersAndLimits() throws {
        let token = "-" + String(repeating: "7", count: 10000) + ".00e+0004"
        for newline in ["\r\n", "\r", "\n"] {
            let source = "{\(newline)\"\\u0061\":\"e\u{301}\",\(newline)\"b\":\(token)}"
            let expected = "{\n  \"\\u0061\": \"e\u{301}\",\n  \"b\": \(token)\n}"
            XCTAssertEqual(Data(try JSONFormatter.format(source).utf8), Data(expected.utf8))
        }
        XCTAssertThrowsError(try JSONFormatter.format("[1,2,3]", limit: 8))
        for invalid in ["[01]", "[1e-]", "[1.]", "[true,]", "\"\\q\"", "[+1]", "[00]"] {
            XCTAssertThrowsError(try JSONFormatter.format(invalid))
        }
    }

    func testDenseMarkdownAndJSON() throws {
        for count in [4000, 8000, 14000] {
            let source = String(repeating: "**bold** _value_\n", count: count)
            let start = Date()
            let tokens = SyntaxHighlighter.tokens(in: source, language: .markdown)
            print("Markdown benchmark bytes=\(source.utf8.count) ms=\(Date().timeIntervalSince(start)*1000)")
            XCTAssertEqual(tokens.count, count * 2)
            XCTAssertTrue(zip(tokens, tokens.dropFirst()).allSatisfy { NSMaxRange($0.range) <= $1.range.location })
        }
        let mixed = "# title\n- [**link**](https://example.org)\n~~~\n**code**\n~~~\n_italic_"
        XCTAssertEqual(
            SyntaxHighlighter.tokens(in: mixed, language: .markdown).map(\.kind),
            [.heading, .link, .code, .code, .code, .keyword])
        let source = "[" + String(repeating: "1,", count: 249999) + "1]"
        let start = Date()
        let output = try JSONFormatter.format(source)
        print("JSON benchmark bytes=\(source.utf8.count) ms=\(Date().timeIntervalSince(start)*1000)")
        XCTAssertTrue(output.hasSuffix("  1\n]"))
    }
}
