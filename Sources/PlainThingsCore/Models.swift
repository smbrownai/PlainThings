import Foundation
import CryptoKit

public enum Language: String, Codable, CaseIterable, Sendable, Identifiable {
    case plainText = "Plain Text", json = "JSON", markdown = "Markdown"
    case python = "Python", shell = "Shell", swift = "Swift"
    case csv = "CSV", tsv = "TSV", yaml = "YAML", sql = "SQL"
    case html = "HTML", javascript = "JavaScript", css = "CSS", typescript = "TypeScript", toml = "TOML"
    case xml = "XML", log = "Log", diff = "Diff/Patch", ini = "INI", jsonLines = "JSON Lines"
    case jsx = "JSX", tsx = "TSX"
    public var delimiter: UInt8? {
        switch self {
        case .csv: 44
        case .tsv: 9
        default: nil
        }
    }
    public var previewTitle: String? {
        if self == .jsonLines { return "Validate JSON Lines" }
        if self == .html { return "HTML Preview" }
        if delimiter != nil { return "Table Preview" }
        return self == .markdown ? "Markdown Preview" : nil
    }
    public var minimumBufferSchema: Int {
        switch self {
        case .xml, .log, .diff, .ini, .jsonLines, .jsx, .tsx: 8
        case .html, .javascript, .css, .typescript, .toml: 7
        case .csv, .tsv, .yaml, .sql: 6
        default: 1
        }
    }
    public var id: String { rawValue }
    public var fileExtension: String {
        switch self {
        case .plainText: "txt"
        case .json: "json"
        case .markdown: "md"
        case .python: "py"
        case .shell: "sh"
        case .swift: "swift"
        case .javascript: "js"
        case .typescript: "ts"
        case .diff: "diff"
        case .jsonLines: "jsonl"
        case .csv, .tsv, .yaml, .sql, .html, .css, .toml, .xml, .log, .ini, .jsx, .tsx: rawValue.lowercased()
        }
    }
    public var importExtensions: [String] {
        switch self {
        case .markdown: [fileExtension, "markdown", "mdown", "mkd"]
        case .shell: [fileExtension, "bash", "zsh", "ksh"]
        case .python: [fileExtension, "pyw", "pyi"]
        case .yaml: [fileExtension, "yml"]
        case .html: [fileExtension, "htm"]
        case .xml: [fileExtension, "plist", "svg", "xsd", "xsl"]
        case .json: [fileExtension, "geojson", "ipynb"]
        case .diff: [fileExtension, "patch"]
        case .ini: [fileExtension, "cfg"]
        case .jsonLines: [fileExtension, "ndjson"]
        case .javascript: [fileExtension, "mjs", "cjs"]
        case .typescript: [fileExtension, "mts", "cts"]
        default: [fileExtension]
        }
    }
    public static func fromExtension(_ value: String) -> Self {
        let ext = value.lowercased()
        return allCases.first { $0.importExtensions.contains(ext) } ?? .plainText
    }
}

public enum Provider: String, Codable, Sendable, CaseIterable, Identifiable {
    case openAI = "ChatGPT", claude = "Claude", gemini = "Gemini", grok = "Grok", apple = "Apple"
    public var id: String { rawValue }
    public var defaultModel: String {
        switch self { case .openAI: "gpt-6.3-astra"; case .claude: "claude-opus-5-5"; case .gemini: "gemini-3.5-flash-lite"; case .grok: "grok-4.7"; case .apple: "Apple On-Device" }
    }
    public var modelsURL: URL? {
        switch self {
        case .openAI: URL(string: "https://api.openai.com/v1/models")!
        case .claude: URL(string: "https://api.anthropic.com/v1/models")!
        case .gemini: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!
        case .grok: URL(string: "https://api.grok.com/v1/models")!
        case .apple: nil
        }
    }
}

public enum TextRange {
    public static func clamped(_ range: NSRange, length: Int) -> NSRange {
        let location = range.location == NSNotFound ? 0 : min(max(0, range.location), length)
        return NSRange(location: location, length: min(max(0, range.length), length - location))
    }
}

public struct SourceSnapshot: Codable, Equatable, Sendable {
    public var bufferID: UUID
    public var revision: Int
    public var location: Int
    public var length: Int
    public var text: String
    public var fingerprint: String?
    public init(buffer: NoteBuffer, range: NSRange, retainText: Bool = true) {
        bufferID = buffer.id; revision = buffer.contentRevision
        let source = buffer.text as NSString
        let safe = TextRange.clamped(range, length: source.length)
        location = safe.location; length = safe.length
        let captured = source.substring(with: safe)
        text = retainText ? captured : ""
        fingerprint = retainText ? nil : Self.digest(captured)
    }
    public func replacing(in buffer: NoteBuffer, with output: String) throws -> String {
        guard buffer.id == bufferID, buffer.contentRevision == revision,
              location >= 0, length >= 0, location <= (buffer.text as NSString).length,
              length <= (buffer.text as NSString).length - location else {
            throw PlainError("The source changed. Copy the result, append it, or create a new buffer instead.")
        }
        let current = (buffer.text as NSString).substring(with: NSRange(location: location, length: length))
        guard fingerprint.map({ Self.digest(current) == $0 }) ?? (current == text) else {
            throw PlainError("The source changed. Copy the result, append it, or create a new buffer instead.")
        }
        return (buffer.text as NSString).replacingCharacters(in: NSRange(location: location, length: length), with: output)
    }
    private static func digest(_ text: String) -> String { LibraryCipher.digest(Data(text.utf8)) }
}

public struct AIEditTargets: Codable, Equatable, Sendable {
    public var insertion: SourceSnapshot
    public var selection: SourceSnapshot?
    public var wholeBuffer: SourceSnapshot
    public init(buffer: NoteBuffer, selection: NSRange) {
        let safe = TextRange.clamped(selection, length: (buffer.text as NSString).length)
        insertion = SourceSnapshot(buffer: buffer, range: NSRange(location: safe.location, length: 0), retainText: false)
        self.selection = safe.length > 0 ? SourceSnapshot(buffer: buffer, range: safe, retainText: false) : nil
        wholeBuffer = SourceSnapshot(buffer: buffer, range: NSRange(location: 0, length: (buffer.text as NSString).length), retainText: false)
    }
}

public struct ChatMessage: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var role: String
    public var text: String
    public var provider: Provider
    public var model: String
    public var date = Date()
    public var complete = true
    public var source: SourceSnapshot?
    public var editTargets: AIEditTargets?
    public init(role: String, text: String, provider: Provider, model: String, complete: Bool = true, source: SourceSnapshot? = nil, editTargets: AIEditTargets? = nil) {
        self.role = role; self.text = text; self.provider = provider; self.model = model
        self.complete = complete; self.source = source
        self.editTargets = editTargets
    }
}

public struct RemoteBinding: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case repository, gist }
    public var kind: Kind
    public var repository: String
    public var branch: String
    public var path: String
    public var gistID: String
    public var version: String
    public var localContentRevision: Int
    public init(kind: Kind, repository: String = "", branch: String = "main", path: String,
                gistID: String = "", version: String, localContentRevision: Int = 0) {
        self.kind = kind; self.repository = repository; self.branch = branch; self.path = path
        self.gistID = gistID; self.version = version; self.localContentRevision = localContentRevision
    }
}

public struct NoteBuffer: Codable, Sendable, Identifiable, Equatable {
    public var schemaVersion = 1
    public var id = UUID()
    public var title: String
    public var text: String {
        didSet { blockBreaks = nil }
    }
    /// UTF-16 positions of ordinary newline characters that separate editor blocks.
    public private(set) var blockBreaks: [Int]?
    public private(set) var hashtags: [String]?
    public var language: Language {
        didSet { schemaVersion = max(schemaVersion, language.minimumBufferSchema) }
    }
    public var created = Date()
    public var modified = Date()
    public var revision = 0
    public var contentRevision = 0
    public var messages: [ChatMessage] = []
    public var remote: RemoteBinding?
    public init(title: String = "Untitled", text: String = "", language: Language = .plainText, blockBreaks: [Int]? = nil, hashtags: [String]? = nil) {
        self.title = title; self.text = text; self.language = language
        schemaVersion = language.minimumBufferSchema
        setBlockBreaks(blockBreaks)
        setHashtags(hashtags)
    }
    public mutating func setHashtags(_ values: [String]?) {
        let tags = Set((values ?? []).compactMap(BufferHashtags.normalize)).sorted()
        hashtags = tags.isEmpty ? nil : tags
        if hashtags != nil { schemaVersion = max(5, schemaVersion) }
    }
    public mutating func setBlockBreaks(_ positions: [Int]?) {
        guard let positions, !positions.isEmpty else { blockBreaks = nil; return }
        let source = text as NSString
        func isBreak(_ offset: Int) -> Bool {
            offset >= 0 && offset < source.length && source.character(at: offset) == 10
        }
        var previous = -1
        for offset in positions {
            guard offset > previous, isBreak(offset) else {
                let valid = Set(positions.filter(isBreak))
                blockBreaks = valid.isEmpty ? nil : valid.sorted()
                if blockBreaks != nil { schemaVersion = max(4, schemaVersion) }
                return
            }
            previous = offset
        }
        blockBreaks = positions
        schemaVersion = max(4, schemaVersion)
    }
    public mutating func appendExchange(_ user: ChatMessage, _ assistant: ChatMessage) {
        // Older apps must recognize newer histories as unsupported, not corrupt.
        switch user.provider {
        case .gemini, .grok: schemaVersion = max(schemaVersion, 3)
        case .apple: schemaVersion = max(schemaVersion, 2)
        case .openAI, .claude: break
        }
        messages.append(contentsOf: [user, assistant])
    }
    public mutating func touch(content: Bool = false) {
        revision += 1; modified = Date()
        if content { contentRevision += 1 }
    }
}

public enum BufferBlocks {
    public static func range(at caret: Int, length: Int, breaks: [Int]) -> NSRange {
        let start = breaks.last(where: { $0 < caret }).map { $0 + 1 } ?? 0
        let end = breaks.first(where: { $0 >= caret }) ?? length
        return NSRange(location: start, length: max(0, end - start))
    }

    public static func replacing(_ range: NSRange, length: Int, breaks: [Int]) -> [Int] {
        let delta = length - range.length
        return breaks.compactMap { offset in
            if offset < range.location { return offset }
            if offset >= NSMaxRange(range) { return offset + delta }
            return nil
        }
    }
}

public struct PlainError: LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

public enum TextFiles {
    public static let maximumBytes = 10 * 1024 * 1024
    public static func decode(_ data: Data) throws -> String {
        guard data.count <= maximumBytes else { throw PlainError("This file exceeds the 10 MiB text-file limit.") }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw PlainError("Only UTF-8 text files are supported. Images, binary files, and other encodings cannot be imported.")
        }
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }
}
