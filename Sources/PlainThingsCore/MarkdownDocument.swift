import Foundation

public indirect enum MarkdownBlock: Equatable, Sendable {
    case paragraph(String)
    case heading(Int, String)
    case code(String)
    case quote([MarkdownBlock])
    case list(start: Int?, items: [[MarkdownBlock]])
    case divider
}

public enum MarkdownDocument {
    public static func parse(_ text: String) -> [MarkdownBlock] {
        parseLines(text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"), depth: 0)
    }
    private struct Marker { var indent: Int; var contentIndent: Int; var number: Int?; var text: String }
    private static let markerPattern = try! NSRegularExpression(pattern: #"^( *)([-+*]|[0-9]{1,9}[.)])([ \t]+)(.*)$"#)
    private static func marker(_ line: String) -> Marker? {
        guard let match = markerPattern.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { return nil }
        let ns = line as NSString; let token = ns.substring(with: match.range(at: 2))
        return Marker(indent: match.range(at: 1).length, contentIndent: match.range(at: 4).location,
                      number: Int(token.dropLast()), text: ns.substring(with: match.range(at: 4)))
    }
    private static func fence(_ line: String) -> (Character, Int)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        return count >= 3 ? (first, count) : nil
    }
    private static func heading(_ line: String) -> (Int, String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let count = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(count), trimmed.dropFirst(count).first == " " else { return nil }
        return (count, String(trimmed.dropFirst(count + 1)))
    }
    private static func divider(_ line: String) -> Bool {
        let value = line.filter { !$0.isWhitespace }
        return value.count >= 3 && (Set(value) == ["-"] || Set(value) == ["*"] || Set(value) == ["_"])
    }
    private static func parseLines(_ lines: [String], depth: Int) -> [MarkdownBlock] {
        guard depth < 64 else { return [.paragraph(lines.joined(separator: "\n"))] }
        var index = 0; var blocks: [MarkdownBlock] = []
        func blank(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }
        func beginsBlock(_ line: String) -> Bool {
            heading(line) != nil || fence(line) != nil || marker(line) != nil || divider(line) || line.trimmingCharacters(in: .whitespaces).hasPrefix(">")
        }
        while index < lines.count {
            if Task.isCancelled { return [] }
            let line = lines[index]
            if blank(line) { index += 1; continue }
            if let (symbol, count) = fence(line) {
                index += 1; var code: [String] = []
                while index < lines.count {
            if Task.isCancelled { return [] }
                    let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    if let (endSymbol, endCount) = fence(lines[index]), endSymbol == symbol, endCount >= count,
                       trimmed.dropFirst(endCount).trimmingCharacters(in: .whitespaces).isEmpty { index += 1; break }
                    code.append(lines[index]); index += 1
                }
                blocks.append(.code(code.joined(separator: "\n"))); continue
            }
            if let (level, text) = heading(line) { blocks.append(.heading(level, text)); index += 1; continue }
            if divider(line) { blocks.append(.divider); index += 1; continue }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                var quoted: [String] = []
                while index < lines.count {
            if Task.isCancelled { return [] }
                    let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard trimmed.hasPrefix(">") else { break }
                    let rest = String(trimmed.dropFirst()); quoted.append(rest.hasPrefix(" ") ? String(rest.dropFirst()) : rest)
                    index += 1
                }
                blocks.append(.quote(parseLines(quoted, depth: depth + 1))); continue
            }
            if let first = marker(line) {
                var items: [[MarkdownBlock]] = []
                while index < lines.count, let item = marker(lines[index]), item.indent == first.indent,
                      (item.number != nil) == (first.number != nil) {
                    index += 1; var body = [item.text]
                    while index < lines.count {
            if Task.isCancelled { return [] }
                        let next = lines[index]
                        if let nextMarker = marker(next), nextMarker.indent == first.indent { break }
                        if blank(next) {
                            if index + 1 < lines.count {
                                let following = lines[index + 1]; let indent = following.prefix(while: { $0 == " " }).count
                                if !blank(following) && indent <= first.indent { break }
                            }
                            body.append(""); index += 1; continue
                        }
                        let indent = next.prefix(while: { $0 == " " }).count
                        if indent >= item.contentIndent {
                            body.append(String(next.dropFirst(item.contentIndent))); index += 1
                        } else if indent > first.indent {
                            body.append(String(next.dropFirst(min(indent, item.contentIndent)))); index += 1
                        } else {
                            if beginsBlock(next) { break }
                            // Common Markdown soft continuation within a list item.
                            body.append(next); index += 1
                        }
                    }
                    items.append(parseLines(body, depth: depth + 1))
                }
                blocks.append(.list(start: first.number, items: items)); continue
            }
            var paragraph: [String] = []
            while index < lines.count && !blank(lines[index]) && (paragraph.isEmpty || !beginsBlock(lines[index])) {
                paragraph.append(lines[index]); index += 1
            }
            var text = ""
            for (offset, piece) in paragraph.enumerated() {
                text += piece.trimmingCharacters(in: .whitespaces)
                if offset + 1 < paragraph.count { text += piece.hasSuffix("  ") ? "\n" : " " }
            }
            blocks.append(.paragraph(text))
        }
        return blocks
    }

    /// Protect image syntax and HTML in inline Markdown. This returns text only,
    /// never HTML, resource views, or network requests.
    public static func inlineText(_ text: String) -> AttributedString {
        let chars = Array(text); var result = ""; var index = 0; var ticks = 0
        var literals: [(String, String)] = []
        let nonce = "PTLITERAL" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        func literal(_ value: String) -> String {
            let key = nonce + String(literals.count) + "END"
            literals.append((key, value)); return key
        }
        func close(from start: Int, open: Character, shut: Character) -> Int? {
            var depth = 0; var cursor = start
            while cursor < chars.count {
                if chars[cursor] == "\\" { cursor += 2; continue }
                if chars[cursor] == open { depth += 1 }
                if chars[cursor] == shut { depth -= 1; if depth == 0 { return cursor } }
                cursor += 1
            }
            return nil
        }
        while index < chars.count {
            let char = chars[index]
            if char == "`" {
                let count = chars[index...].prefix(while: { $0 == "`" }).count
                if ticks == 0 { ticks = count } else if ticks == count { ticks = 0 }
                result += String(repeating: "`", count: count); index += count; continue
            }
            if ticks == 0, char == "!", index + 1 < chars.count, chars[index + 1] == "[",
               let bracket = close(from: index + 1, open: "[", shut: "]") {
                var end = bracket
                if bracket + 1 < chars.count {
                    let next = chars[bracket + 1]
                    if next == "(", let parenthesis = close(from: bracket + 1, open: "(", shut: ")") { end = parenthesis }
                    else if next == "[", let reference = close(from: bracket + 1, open: "[", shut: "]") { end = reference }
                }
                result += literal(String(chars[index...end])); index = end + 1; continue
            }
            if ticks == 0 && char == "<", let end = chars[index...].firstIndex(of: ">") {
                let value = String(chars[index...end])
                if !value.hasPrefix("<https://") && !value.hasPrefix("<http://") && !value.hasPrefix("<mailto:") {
                    result += literal(value); index = end + 1; continue
                }
            }
            result.append(char); index += 1
        }
        var attributed = (try? AttributedString(markdown: result, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(result)
        for (key, value) in literals {
            if let range = attributed.range(of: key) {
                var replacement = AttributedString(value)
                if let attributes = attributed[range].runs.first?.attributes { replacement.mergeAttributes(attributes) }
                replacement.link = nil
                attributed.replaceSubrange(range, with: replacement)
            }
        }
        return attributed
    }
}
