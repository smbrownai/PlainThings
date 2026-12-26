import Foundation

/// Syntax is ASCII. Copy original UTF-8 slices so numbers and escape sequences never round-trip through Foundation values.
public enum JSONFormatter {
    public static let maximumOutputBytes = 64 * 1024 * 1024

    public static func format(_ source: String) throws -> String {
        try format(source, limit: maximumOutputBytes)
    }

    static func format(_ source: String, limit: Int) throws -> String {
        var parser = Parser(input: Array(source.utf8), limit: limit)
        try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.current == nil else { throw parser.invalid }
        return String(decoding: parser.output, as: UTF8.self)
    }

    public struct LineValidation: Sendable {
        public let count: Int
        public let invalidLines: IndexSet
    }

    public static func validateLines(_ source: String) throws -> LineValidation {
        var invalid = IndexSet(), count = 0
        let bytes = source.utf8
        var start = bytes.startIndex
        while start != bytes.endIndex {
            try Task.checkCancellation()
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            count += 1
            var parser = Parser(input: Array(bytes[start..<end]), limit: 0, validating: true)
            do {
                try parser.value(depth: 0)
                parser.skipSpace()
                if parser.current != nil { invalid.insert(count) }
            } catch is CancellationError { throw CancellationError() }
            catch { invalid.insert(count) }
            start = end == bytes.endIndex ? end : bytes.index(after: end)
        }
        return LineValidation(count: count, invalidLines: invalid)
    }

    private struct Parser {
        let input: [UInt8]
        let limit: Int
        var validating = false
        var output = [UInt8]()
        var i = 0
        var current: UInt8? { i < input.count ? input[i] : nil }
        var invalid: PlainError { PlainError("Invalid JSON near byte \(i + 1). The buffer was not changed.") }
        mutating func skipSpace() {
            while let c = current, c == 32 || c == 9 || c == 10 || c == 13 { i += 1 }
        }
        mutating func take(_ c: UInt8) -> Bool {
            guard current == c else { return false }
            i += 1
            return true
        }
        func check(_ n: Int) throws {
            guard n <= limit - output.count else {
                throw PlainError("Formatted JSON exceeds the output limit. The buffer was not changed.")
            }
        }
        mutating func emit(_ byte: UInt8) throws {
            guard !validating else { return }
            try check(1)
            output.append(byte)
        }
        mutating func copy(from start: Int) throws {
            guard !validating else { return }
            try check(i - start)
            output.append(contentsOf: input[start..<i])
        }
        mutating func newline(_ depth: Int) throws {
            guard !validating else { return }
            try emit(10)
            try check(depth * 2)
            output.append(contentsOf: repeatElement(32, count: depth * 2))
        }
        mutating func string() throws {
            let start = i
            guard take(34) else { throw invalid }
            var escaped = false
            while let c = current {
                guard c >= 32 else { throw invalid }
                i += 1
                if c == 34 {
                    if escaped {
                        guard
                            (try? JSONSerialization.jsonObject(with: Data(input[start..<i]), options: .fragmentsAllowed))
                                is String
                        else { throw invalid }
                    }
                    try copy(from: start)
                    return
                }
                if c == 92 {
                    escaped = true
                    guard current != nil else { throw invalid }
                    i += 1
                }
            }
            throw invalid
        }
        mutating func digits() throws {
            let start = i
            while let c = current, c >= 48 && c <= 57 { i += 1 }
            if i == start { throw invalid }
        }
        mutating func value(depth: Int) throws {
            try Task.checkCancellation()
            guard depth < 256 else { throw PlainError("JSON nesting exceeds the supported 256 levels.") }
            skipSpace()
            guard let first = current else { throw invalid }
            switch first {
            case 123, 91:
                let close: UInt8 = first == 123 ? 125 : 93
                i += 1
                try emit(first)
                skipSpace()
                if take(close) {
                    try emit(close)
                    return
                }
                while true {
                    try newline(depth + 1)
                    if first == 123 {
                        try string()
                        skipSpace()
                        guard take(58) else { throw invalid }
                        try emit(58)
                        try emit(32)
                    }
                    try value(depth: depth + 1)
                    skipSpace()
                    if take(close) { break }
                    guard take(44) else { throw invalid }
                    try emit(44)
                    skipSpace()
                }
                try newline(depth)
                try emit(close)
            case 34: try string()
            case 116, 102, 110:
                let word = first == 116 ? "true" : first == 102 ? "false" : "null"
                for byte in word.utf8 {
                    guard take(byte) else { throw invalid }
                    try emit(byte)
                }
            default:
                let start = i
                _ = take(45)
                if !take(48) { try digits() }
                if take(46) { try digits() }
                if take(69) || take(101) {
                    if !take(43) { _ = take(45) }
                    try digits()
                }
                try copy(from: start)
            }
        }
    }
}
