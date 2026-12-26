import Foundation

/// A preview page retains only the requested cells, even when a buffer contains millions of separators.
public struct DelimitedTable: Sendable {
    public static let rowsPerPage = 100
    public static let columnsPerPage = 24
    public private(set) var rows: [[String]] = []
    public private(set) var rowCount = 0
    public private(set) var columnCount = 0

    public init(_ text: String, delimiter: UInt8, rowPage: Int = 0, columnPage: Int = 0) throws {
        let bytes = text.utf8
        var cursor = bytes.startIndex
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { cursor = bytes.index(cursor, offsetBy: 3) }
        let rowStart = rowPage * Self.rowsPerPage
        let columnStart = columnPage * Self.columnsPerPage
        var pageRows: [[String]] = []
        var rowNumber = 0
        var widest = 0
        var scanned = 0
        while cursor < bytes.endIndex {
            var row: [String] = []
            var column = 0
            let visibleRow = (rowStart..<rowStart + Self.rowsPerPage).contains(rowNumber)
            while true {
                let keep = visibleRow && (columnStart..<columnStart + Self.columnsPerPage).contains(column)
                let quoted = cursor < bytes.endIndex && bytes[cursor] == 34
                if quoted { bytes.formIndex(after: &cursor) }
                let start = cursor
                var end = cursor
                var escaped = false
                while true {
                    if scanned.isMultiple(of: 4096) { try Task.checkCancellation() }
                    scanned += 1
                    end = cursor
                    guard cursor < bytes.endIndex else {
                        if quoted { throw PlainError("Missing closing quote in row \(rowNumber + 1), column \(column + 1).") }
                        break
                    }
                    let byte = bytes[cursor]
                    if quoted && byte == 34 {
                        bytes.formIndex(after: &cursor)
                        if cursor == bytes.endIndex || bytes[cursor] != 34 { break }
                        escaped = true
                    } else if !quoted && (byte == delimiter || byte == 10 || byte == 13) {
                        break
                    }
                    bytes.formIndex(after: &cursor)
                }
                if keep {
                    let value = String(decoding: bytes[start..<end], as: UTF8.self)
                    row.append(escaped ? value.replacingOccurrences(of: "\"\"", with: "\"") : value)
                }
                column += 1
                guard cursor < bytes.endIndex else { break }
                let separator = bytes[cursor]
                bytes.formIndex(after: &cursor)
                if separator == delimiter { continue }
                guard separator == 10 || separator == 13 else {
                    throw PlainError("Expected a separator after the closing quote in row \(rowNumber + 1), column \(column).")
                }
                if separator == 13 && cursor < bytes.endIndex && bytes[cursor] == 10 {
                    bytes.formIndex(after: &cursor)
                }
                break
            }
            if visibleRow { pageRows.append(row) }
            widest = max(widest, column)
            rowNumber += 1
        }
        rows = pageRows
        rowCount = rowNumber
        columnCount = widest
    }
}
