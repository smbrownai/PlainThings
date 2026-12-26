import Foundation

public struct SyntaxToken: Equatable, Sendable {
    public enum Kind: Sendable { case string, comment, number, keyword, heading, code, link }
    public var range: NSRange
    public var kind: Kind
    public init(_ range: NSRange, _ kind: Kind) { self.range = range; self.kind = kind }
}

public enum SyntaxHighlighter {
    private static let javascriptWords = Set("as async await break case catch class const continue debugger default delete do else export extends false finally for from function get if implements import in instanceof let new null of return set static super switch this throw true try typeof undefined var void while with yield".components(separatedBy: " "))
    private static let keywords: [Language:Set<String>] = [
        .javascript: javascriptWords,
        .typescript: javascriptWords.union("abstract any asserts bigint boolean declare enum infer interface is keyof module namespace never number object override private protected public readonly satisfies string symbol type unknown".components(separatedBy: " ")),
        .toml: ["true", "false", "inf", "nan"],
        .sql: Set("select from where insert into values update set delete create drop alter table view index join inner left right full outer cross on as distinct and or not null is like in between exists group by order asc desc having limit offset with union all case when then else end count sum avg min max primary key references begin commit rollback true false".split(separator: " ").map(String.init)),
        .yaml: ["true", "false", "null"],
        .json: ["true", "false", "null"],
        .python: Set("def class if else elif for while in is not and or return import from as try except finally with async await None True False pass raise yield lambda global nonlocal break continue del assert".split(separator: " ").map(String.init)),
        .shell: Set("if then else elif fi for do done case esac function export in while until select local readonly return break continue".split(separator: " ").map(String.init)),
        .swift: Set("import let var func struct class enum actor protocol extension if else guard switch case return throw throws try catch async await public private internal fileprivate open static self Self nil true false some any inout for in while init deinit override final mutating nonisolated isolated associatedtype typealias where defer do repeat break continue".split(separator: " ").map(String.init)),
    ]
    public static let maximumHighlightBytes = 250_000
    public static func tokens(in source: String, language requested: Language) -> [SyntaxToken] {
        let component = requested == .jsx || requested == .tsx
        let language: Language = switch requested {
        case .jsonLines: .json
        case .jsx: .javascript
        case .tsx: .typescript
        default: requested
        }
        guard language != .plainText, language.delimiter == nil, source.utf8.count <= maximumHighlightBytes else { return [] }
        if language == .markdown { return markdownTokens(source) }
        if [.ini, .log, .diff].contains(language) { return lineTokens(source, language: language) }
        if language == .html || language == .xml { return htmlTokens(source) }
        let javascriptSyntax = language == .javascript || language == .typescript
        let units = Array(source.utf16); var index = 0; var result: [SyntaxToken] = []
        let words = keywords[language] ?? []
        func matches(_ value: [UInt16], at offset: Int) -> Bool {
            offset + value.count <= units.count && units[offset..<(offset + value.count)].elementsEqual(value)
        }
        func wordUnit(_ value: UInt16) -> Bool { (65...90).contains(value) || (97...122).contains(value) || value == 95 || value >= 128 || (48...57).contains(value) }
        enum Mode { case script, tag, children }
        var mode = Mode.script
        var elements = [Mode](), braces = [Mode]()
        var closingTag = false
        while index < units.count {
            if Task.isCancelled { return [] }
            let start = index; let unit = units[index]
            if component {
                func tagName(_ c: UInt16) -> Bool { wordUnit(c) || [45, 46, 58].contains(c) }
                if mode != .tag && unit == 60 && index + 1 < units.count {
                    let next = units[index + 1]
                    // A tag in a script expression starts where an operand can begin.
                    var previous = index
                    while previous > 0 && [9, 10, 13, 32].contains(units[previous - 1]) { previous -= 1 }
                    let operand = previous == 0 || !wordUnit(units[previous - 1]) ||
                        (result.last.map { $0.kind == .keyword && NSMaxRange($0.range) == previous } ?? false)
                    if (mode == .children || operand) && (next == 62 || next == 47 || (tagName(next) && !(48...57).contains(next))) {
                        closingTag = next == 47
                        if !closingTag { elements.append(mode) }
                        mode = .tag
                        index += closingTag ? 2 : 1
                        while index < units.count && tagName(units[index]) { index += 1 }
                        result.append(.init(NSRange(location: start, length: index - start), .keyword))
                        continue
                    }
                }
                if mode == .tag && (unit == 62 || matches([47, 62], at: index)) {
                    index += unit == 62 ? 1 : 2
                    mode = closingTag || unit == 47 ? elements.popLast() ?? .script : .children
                    closingTag = false
                    result.append(.init(NSRange(location: start, length: index - start), .keyword))
                    continue
                }
                if unit == 123 { braces.append(mode); mode = .script; index += 1; continue }
                if unit == 125 && mode == .script { mode = braces.popLast() ?? .script; index += 1; continue }
                if mode == .children { index += 1; continue }
                if mode == .tag && tagName(unit) {
                    index += 1
                    while index < units.count && tagName(units[index]) { index += 1 }
                    result.append(.init(NSRange(location: start, length: index - start), .code))
                    continue
                }
            }
            let hashComment = (language == .python || language == .shell || language == .yaml) && unit == 35 &&
                (language == .python || index == 0 || [9, 10, 13, 32, 59, 40, 41].contains(units[index - 1]))
            if language == .toml && unit == 91 {
                var lineStart = index
                while lineStart > 0 && [9, 32].contains(units[lineStart - 1]) { lineStart -= 1 }
                if lineStart == 0 || [10, 13].contains(units[lineStart - 1]) {
                    let arrayTable = matches([91, 91], at: index)
                    index += arrayTable ? 2 : 1
                    while index < units.count && ![10, 13, 93].contains(units[index]) { index += 1 }
                    if index < units.count && units[index] == 93 { index += 1 }
                    if arrayTable && index < units.count && units[index] == 93 { index += 1 }
                    result.append(.init(NSRange(location: start, length: index - start), .heading))
                    continue
                }
            }
            if (language == .toml && unit == 35) || hashComment || (language == .sql && matches([45, 45], at: index)) || ((language == .swift || javascriptSyntax) && matches([47, 47], at: index)) {
                while index < units.count && units[index] != 10 && units[index] != 13 { index += 1 }
                result.append(.init(NSRange(location: start, length: index - start), .comment)); continue
            }
            if (language == .swift || language == .sql || language == .css || javascriptSyntax) && matches([47, 42], at: index) {
                index += 2; var nesting = 1
                while index < units.count && nesting > 0 {
                    if (language == .swift || language == .sql) && matches([47, 42], at: index) { nesting += 1; index += 2 }
                    else if matches([42, 47], at: index) { nesting -= 1; index += 2 }
                    else { index += 1 }
                }
                result.append(.init(NSRange(location: start, length: index - start), .comment)); continue
            }
            var quoteStart = index; var hashes = 0
            if language == .swift && unit == 35 {
                while quoteStart < units.count && units[quoteStart] == 35 { hashes += 1; quoteStart += 1 }
            }
            let quote = quoteStart < units.count ? units[quoteStart] : 0
            if quoteStart > start && quote != 34 { index = quoteStart; continue }
            if (javascriptSyntax && quote == 96) || quote == 34 || (quote == 39 && language != .json && language != .swift) {
                let triple = (language == .swift || language == .python || language == .toml) && matches([quote, quote, quote], at: quoteStart)
                let delimiter = Array(repeating: quote, count: triple ? 3 : 1) + Array(repeating: UInt16(35), count: hashes)
                index = quoteStart + (triple ? 3 : 1)
                while index < units.count {
                    if matches(delimiter, at: index) {
                        index += delimiter.count
                        if (language == .sql || (language == .yaml && quote == 39)), index < units.count, units[index] == quote {
                            index += 1
                            continue
                        }
                        break
                    }
                    if units[index] == 92 && language != .sql && !((language == .shell || language == .yaml || language == .toml) && quote == 39) {
                        if hashes == 0 { index = min(units.count, index + 2); continue }
                        if matches([92] + Array(repeating: UInt16(35), count: hashes), at: index) {
                            index = min(units.count, index + hashes + 2); continue
                        }
                    }
                    if !triple && quote != 96 && language != .shell && language != .sql && units[index] == 10 { break }
                    index += 1
                }
                result.append(.init(NSRange(location: start, length: index - start), .string)); continue
            }
            if (48...57).contains(unit) {
                index += 1
                while index < units.count && ((48...57).contains(units[index]) || [46, 95].contains(units[index])) { index += 1 }
                if index < units.count && [101, 69].contains(units[index]) {
                    index += 1
                    if index < units.count && [43, 45].contains(units[index]) { index += 1 }
                    while index < units.count && (48...57).contains(units[index]) { index += 1 }
                }
                result.append(.init(NSRange(location: start, length: index - start), .number)); continue
            }
            if language == .css && [35, 46, 64].contains(unit) {
                index += 1
                while index < units.count && (wordUnit(units[index]) || units[index] == 45) { index += 1 }
                result.append(.init(NSRange(location: start, length: index - start), .code))
                continue
            }
            if wordUnit(unit) {
                index += 1
                while index < units.count && (wordUnit(units[index]) || ((language == .css || language == .toml) && units[index] == 45)) { index += 1 }
                if language == .css || language == .toml {
                    var next = index
                    while next < units.count && [9, 32].contains(units[next]) { next += 1 }
                    if next < units.count && ((language == .css && [58, 123].contains(units[next])) || (language == .toml && units[next] == 61)) {
                        result.append(.init(NSRange(location: start, length: index - start), .keyword))
                        continue
                    }
                }
                let word = String(decoding: units[start..<index], as: UTF16.self)
                if (language == .yaml && index < units.count && units[index] == 58) || words.contains(language == .sql ? word.lowercased() : word) { result.append(.init(NSRange(location: start, length: index - start), .keyword)) }
                continue
            }
            index += 1
        }
        return result
    }
    private static func htmlTokens(_ source: String) -> [SyntaxToken] {
        let units = Array(source.utf16)
        var i = 0, tokens: [SyntaxToken] = []
        func starts(_ bytes: [UInt16]) -> Bool {
            i + bytes.count <= units.count && units[i..<(i + bytes.count)].elementsEqual(bytes)
        }
        func space(_ c: UInt16) -> Bool { [9, 10, 12, 13, 32].contains(c) }
        func alpha(_ c: UInt16) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
        func emit(_ start: Int, _ kind: SyntaxToken.Kind) {
            if i > start { tokens.append(.init(NSRange(location: start, length: i - start), kind)) }
        }
        while i < units.count {
            if Task.isCancelled { return [] }
            guard units[i] == 60 else { i += 1; continue }
            let start = i
            if starts([60, 33, 91, 67, 68, 65, 84, 65, 91]) {
                i += 9
                while i < units.count && !starts([93, 93, 62]) { i += 1 }
                i = min(units.count, i + 3)
                emit(start, .string)
                continue
            }
            if starts([60, 33, 45, 45]) {
                i += 4
                while i < units.count && !starts([45, 45, 62]) { i += 1 }
                i = min(units.count, i + 3)
                emit(start, .comment)
                continue
            }
            i += 1
            if i < units.count && [47, 33, 63].contains(units[i]) { i += 1 }
            guard i < units.count, alpha(units[i]) || units[i] == 95 || units[i] >= 128 else { continue }
            while i < units.count && !space(units[i]) && ![47, 62].contains(units[i]) { i += 1 }
            emit(start, .keyword)
            while i < units.count {
                let attribute = i
                let c = units[i]
                if c == 62 { i += 1; emit(attribute, .keyword); break }
                if c == 47 || space(c) { i += 1; continue }
                if c == 61 {
                    i += 1
                    while i < units.count && space(units[i]) { i += 1 }
                    let value = i
                    if i < units.count && [34, 39].contains(units[i]) {
                        let quote = units[i]
                        i += 1
                        while i < units.count && units[i] != quote { i += 1 }
                        if i < units.count { i += 1 }
                    } else {
                        while i < units.count && !space(units[i]) && units[i] != 62 { i += 1 }
                    }
                    emit(value, .string)
                } else {
                    while i < units.count && !space(units[i]) && ![47, 61, 62].contains(units[i]) { i += 1 }
                    emit(attribute, .code)
                }
            }
        }
        return tokens
    }
    private static let logFields = try! NSRegularExpression(pattern: #"(?i)\b(?:\d{4}-\d{2}-\d{2}(?:[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?)?|\d{2}:\d{2}:\d{2}|TRACE|DEBUG|INFO|NOTICE|WARN(?:ING)?|ERROR|FATAL|CRITICAL)\b"#)
    private static func lineTokens(_ source: String, language: Language) -> [SyntaxToken] {
        let text = source as NSString
        var result = [SyntaxToken]()
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, range, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let line else { return }
            switch language {
            case .diff:
                let kind: SyntaxToken.Kind
                if line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("+++ ") || line.hasPrefix("--- ") { kind = .heading }
                else if line.hasPrefix("+") { kind = .string }
                else if line.hasPrefix("-") { kind = .keyword }
                else { return }
                result.append(.init(range, kind))
            case .ini:
                let clean = line.trimmingCharacters(in: .whitespaces)
                if clean.hasPrefix(";") || clean.hasPrefix("#") { result.append(.init(range, .comment)) }
                else if clean.hasPrefix("[") && clean.contains("]") { result.append(.init(range, .heading)) }
                else if let separator = line.firstIndex(where: { $0 == "=" || $0 == ":" }) {
                    for (part, kind) in [(line[..<separator], SyntaxToken.Kind.keyword), (line[line.index(after: separator)...], .string)] where !part.isEmpty {
                        let local = NSRange(part.startIndex..<part.endIndex, in: line)
                        result.append(.init(NSRange(location: range.location + local.location, length: local.length), kind))
                    }
                }
            case .log:
                for match in logFields.matches(in: line, range: NSRange(location: 0, length: range.length)) {
                    let field = (line as NSString).substring(with: match.range)
                    let kind: SyntaxToken.Kind = field.first?.isNumber == true ? .number :
                        ["ERROR", "FATAL", "CRITICAL", "WARN", "WARNING"].contains(field.uppercased()) ? .keyword : .code
                    result.append(.init(NSRange(location: range.location + match.range.location, length: match.range.length), kind))
                }
            default: break
            }
        }
        return result
    }
    private static let expressions: [(NSRegularExpression, SyntaxToken.Kind)] = [(try! NSRegularExpression(pattern: #"`+[^`]*`+"#), .code), (try! NSRegularExpression(pattern: #"!?\[[^\]]+\]\([^)]+\)"#), .link), (try! NSRegularExpression(pattern: #"\*\*[^*]+\*\*|_[^_]+_"#), .keyword)]
    private static func markdownTokens(_ source: String) -> [SyntaxToken] {
        let text = source as NSString; var result: [SyntaxToken] = []; var fenced: Character?
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) { line, range, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let line else { return }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = trimmed.first!
                if fenced == marker { fenced = nil } else if fenced == nil { fenced = marker }
                result.append(.init(range, .code)); return
            }
            if fenced != nil { result.append(.init(range, .code)); return }
            let heading = trimmed.prefix(while: { $0 == "#" }).count
            if (1...6).contains(heading), trimmed.dropFirst(heading).first?.isWhitespace == true {
                result.append(.init(range, .heading))
                return
            }
            // Each regex emits disjoint ordered ranges. Earlier rules have precedence.
            var spans: [SyntaxToken] = []
            for (regex, kind) in expressions {
                var cursor = 0
                var merged: [SyntaxToken] = []
                for hit in regex.matches(in: line, range: NSRange(location: 0, length: range.length)) {
                    let match = NSRange(location: range.location + hit.range.location, length: hit.range.length)
                    while cursor < spans.count, NSMaxRange(spans[cursor].range) <= match.location {
                        merged.append(spans[cursor])
                        cursor += 1
                    }
                    if cursor == spans.count || spans[cursor].range.location >= NSMaxRange(match) {
                        merged.append(.init(match, kind))
                    }
                }
                merged.append(contentsOf: spans[cursor...])
                spans = merged
            }
            result.append(contentsOf: spans)
        }
        return result
    }
}
