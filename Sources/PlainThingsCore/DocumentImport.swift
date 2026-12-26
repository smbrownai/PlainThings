import CZlib
import Foundation
import PDFKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import UniformTypeIdentifiers

public struct ImportedDocument: Sendable {
    public let title: String
    public let text: String
    public let language: Language
    public init(title: String, text: String, language: Language) {
        self.title = title
        self.text = text
        self.language = language
    }
}
public enum DocumentImport {
    public static let maximumWordBytes = 20 * 1024 * 1024
    private static let extensions = Language.allCases.flatMap(\.importExtensions) + ["docx", "pdf", "rtf"]
    private static let shellStartupFiles: Set<String> = [
        ".profile", ".bashrc", ".bash_profile", ".bash_login", ".bash_logout",
        ".zshenv", ".zprofile", ".zshrc", ".zlogin", ".zlogout", ".kshrc", ".mkshrc",
        ".cshrc", ".tcshrc", ".login", ".logout", "config.fish",
        "profile", "bashrc", "bash.bashrc", "zshenv", "zprofile", "zshrc", "zlogin", "zlogout"
    ]

    private static func namedLanguage(for url: URL) -> Language? {
        let name = url.lastPathComponent.lowercased()
        if shellStartupFiles.contains(name) { return .shell }
        if name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env") { return .plainText }
        return nil
    }

    public static let allowedContentTypes: [UTType] = {
        // File providers can identify dotfiles only as generic data; read() checks their contents.
        var types: [UTType] = [.data, .text, .json]
        for ext in extensions {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
        }
        return types
    }()

    public static func supportsDrop(_ url: URL) -> Bool {
        url.isFileURL && (namedLanguage(for: url) != nil || extensions.contains(url.pathExtension.lowercased()))
    }
    public static func read(_ url: URL) throws -> ImportedDocument {
        guard url.isFileURL else { throw PlainError("Choose a local file to import.") }
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else {
            throw PlainError("Choose a regular document file, not a folder or device.")
        }
        let named = namedLanguage(for: url)
        let ext = named?.fileExtension ?? url.pathExtension.lowercased()
        guard !["doc", "docm", "rtfd"].contains(ext) else {
            throw PlainError(
                "Choose a DOCX, PDF, RTF, or UTF-8 text file. Legacy, macro-enabled and other document formats are not supported."
            )
        }
        let extracting = ["docx", "pdf", "rtf"].contains(ext)
        let limit = extracting ? maximumWordBytes : TextFiles.maximumBytes
        guard values.fileSize ?? 0 <= limit else {
            throw PlainError("The file exceeds the \(extracting ? "20 MiB document" : "10 MiB text") import limit.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.boundedRead(limit: limit)
        guard data.count <= limit, values.fileSize == data.count else {
            throw PlainError("The file changed while being read.")
        }
        let text: String
        switch ext {
        case "docx": text = try wordText(data)
        case "pdf":
            guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying else {
                throw PlainError("Choose a readable PDF that permits text extraction.")
            }
            var pages = [String]()
            var bytes = 0
            for index in 0..<pdf.pageCount {
                try Task.checkCancellation()
                guard let page = pdf.page(at: index) else { throw PlainError("A PDF page could not be read.") }
                let content = page.string ?? ""
                bytes += content.utf8.count + (index == 0 ? 0 : 1)
                guard bytes <= TextFiles.maximumBytes else { throw PlainError("Extracted PDF text exceeds 10 MiB.") }
                pages.append(content)
            }
            guard pages.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw PlainError("This PDF contains no extractable text.")
            }
            text = pages.joined(separator: "\n")
        case "rtf":
            guard data.starts(with: Data(#"{\rtf"#.utf8)),
                  let body = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) else {
                throw PlainError("This RTF document could not be read.")
            }
            text = body.string.replacingOccurrences(of: "\u{FFFC}", with: "")
            guard text.utf8.count <= TextFiles.maximumBytes else { throw PlainError("Extracted RTF text exceeds 10 MiB.") }
        default: text = try TextFiles.decode(data)
        }
        try Task.checkCancellation()
        return .init(
            title: named == nil ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent, text: text,
            language: extracting ? .plainText : (named ?? .fromExtension(ext)))
    }
    public static func wordText(_ data: Data) throws -> String {
        guard data.count <= maximumWordBytes else {
            throw PlainError("The Word document exceeds the 20 MiB import limit.")
        }
        let archive = try WordZip(data)
        let types = try archive.part("[Content_Types].xml", limit: 1024 * 1024)
        let content = WordContentTypeParser()
        try parse(types, delegate: content)
        guard content.mainParts.count == 1, let part = content.mainParts.first else {
            throw PlainError(
                "This is not a supported .docx Word document. Save an unencrypted .docx copy in Word first.")
        }
        let xml = try archive.part(part, limit: maximumWordBytes)
        let body = WordBodyParser()
        try parse(xml, delegate: body)
        guard body.documentFound, body.bodyFound else {
            throw PlainError("The Word document has no readable main body.")
        }
        var result = body.output
        if result.unicodeScalars.last?.value == 10 { result.unicodeScalars.removeLast() }
        guard result.utf8.count <= TextFiles.maximumBytes else {
            throw PlainError("Extracted Word text exceeds the 10 MiB buffer import limit.")
        }
        return result
    }
    private static func parse(_ data: Data, delegate: BoundedWordXML) throws {
        let encodings: [String.Encoding] = [
            .utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian,
        ]
        guard data.range(of: Data("<!DOCTYPE".utf8)) == nil, data.range(of: Data("<!ENTITY".utf8)) == nil,
            !encodings.contains(where: {
                guard let xml = String(data: data, encoding: $0) else { return false }
                return xml.contains("<!DOCTYPE") || xml.contains("<!ENTITY")
            })
        else { throw PlainError("Word documents containing XML DTD/entity declarations are not supported.") }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), delegate.failure == nil else {
            throw delegate.failure ?? PlainError("The Word XML is malformed or unsupported. No buffer was created.")
        }
        try Task.checkCancellation()
    }
}

private struct WordZip {
    struct Entry {
        var name: String
        var flags: Int
        var method: Int
        var crc: UInt32
        var compressed: Int
        var expanded: Int
        var offset: Int
    }
    let data: Data
    let central: Int
    let entries: [String: Entry]
    init(_ data: Data) throws {
        self.data = data
        guard data.count >= 22 else {
            throw PlainError(
                "This is not a readable .docx file. Password-protected Word files must be saved as an unencrypted .docx copy first."
            )
        }
        var end: Int?
        for i in stride(from: data.count - 22, through: max(0, data.count - 65557), by: -1) {
            if try Self.u32(data, i) == 0x0605_4b50, i + 22 + (try Self.u16(data, i + 20)) == data.count {
                end = i
                break
            }
        }
        guard let end else { throw PlainError("The Word ZIP package is damaged, encrypted or unsupported.") }
        let count = try Self.u16(data, end + 10)
        let size = Int(try Self.u32(data, end + 12))
        let start = Int(try Self.u32(data, end + 16))
        guard try Self.u16(data, end + 4) == 0, try Self.u16(data, end + 6) == 0, try Self.u16(data, end + 8) == count,
            count > 0, count <= 4096, start <= end, size <= end - start
        else { throw PlainError("Unsupported or oversized Word ZIP directory.") }
        central = start
        var index = start
        var map: [String: Entry] = [:]
        for _ in 0..<count {
            guard try Self.u32(data, index) == 0x0201_4b50, index + 46 <= start + size else {
                throw PlainError("Invalid Word ZIP directory.")
            }
            let nameSize = try Self.u16(data, index + 28)
            let extra = try Self.u16(data, index + 30)
            let comment = try Self.u16(data, index + 32)
            guard index + 46 + nameSize + extra + comment <= start + size,
                let name = String(data: data[(index + 46)..<(index + 46 + nameSize)], encoding: .utf8), map[name] == nil
            else { throw PlainError("Unsupported or duplicate Word ZIP filename.") }
            let entry = try Entry(
                name: name, flags: Self.u16(data, index + 8), method: Self.u16(data, index + 10),
                crc: Self.u32(data, index + 16), compressed: Int(Self.u32(data, index + 20)),
                expanded: Int(Self.u32(data, index + 24)), offset: Int(Self.u32(data, index + 42)))
            map[name] = entry
            index += 46 + nameSize + extra + comment
        }
        guard index == start + size else { throw PlainError("Invalid Word ZIP directory size.") }
        entries = map
    }
    func part(_ name: String, limit: Int) throws -> Data {
        try Task.checkCancellation()
        guard let e = entries[name], e.flags & 1 == 0, [0, 8].contains(e.method), e.expanded <= limit,
            e.offset <= central - 30,
            try Self.u32(data, e.offset) == 0x0403_4b50, try Self.u16(data, e.offset + 6) == e.flags,
            try Self.u16(data, e.offset + 8) == e.method
        else { throw PlainError("A required Word part is missing, encrypted, too large or unsupported.") }
        let nameSize = try Self.u16(data, e.offset + 26)
        let extra = try Self.u16(data, e.offset + 28)
        let begin = e.offset + 30 + nameSize + extra
        guard begin <= central, e.compressed <= central - begin,
            String(data: data[(e.offset + 30)..<(e.offset + 30 + nameSize)], encoding: .utf8) == name
        else { throw PlainError("Invalid Word ZIP part location.") }
        let compressed = Data(data[begin..<(begin + e.compressed)])
        let result: Data
        if e.method == 0 {
            guard e.compressed == e.expanded else { throw PlainError("Invalid stored Word part size.") }
            result = compressed
        } else {
            var output = Data(count: max(1, e.expanded))
            var stream = z_stream()
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw PlainError("Could not open compressed Word text.")
            }
            defer { inflateEnd(&stream) }
            let status = output.withUnsafeMutableBytes { out in
                compressed.withUnsafeBytes { input in
                    stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                    stream.avail_in = uInt(compressed.count)
                    stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(out.count)
                    return inflate(&stream, Z_FINISH)
                }
            }
            guard status == Z_STREAM_END, stream.total_out == e.expanded, stream.total_in == e.compressed else {
                throw PlainError("The Word text is damaged or exceeds its declared size.")
            }
            output.count = e.expanded
            result = output
        }
        let crc = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(result.count)) }
        guard UInt32(crc) == e.crc else { throw PlainError("The Word text failed its ZIP integrity check.") }
        return result
    }
    static func u16(_ data: Data, _ offset: Int) throws -> Int {
        guard offset >= 0, offset <= data.count - 2 else { throw PlainError("Truncated Word ZIP data.") }
        return Int(data[offset]) | Int(data[offset + 1]) << 8
    }
    static func u32(_ data: Data, _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset <= data.count - 4 else { throw PlainError("Truncated Word ZIP data.") }
        return UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(
            data[offset + 3]) << 24
    }
}

private class BoundedWordXML: NSObject, XMLParserDelegate {
    var failure: PlainError?
    var depth = 0, nodes = 0
    func fail(_ parser: XMLParser, _ text: String) {
        failure = PlainError(text)
        parser.abortParsing()
    }
    func begin(_ parser: XMLParser) -> Bool {
        depth += 1
        nodes += 1
        if depth > 256 || nodes > 1_000_000 || Task.isCancelled {
            fail(parser, "Word XML is too complex or import was cancelled.")
            return false
        }
        return true
    }
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        fail(parser, "Word documents containing XML entity declarations are not supported.")
    }
    func parser(
        _ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?
    ) { fail(parser, "External XML entities are not supported.") }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        fail(parser, "External XML entities are not supported.")
        return nil
    }
}
private final class WordContentTypeParser: BoundedWordXML {
    var mainParts: [String] = []
    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        guard begin(parser) else { return }
        if name == "Override", namespaceURI == "http://schemas.openxmlformats.org/package/2006/content-types",
            attributes["ContentType"]
                == "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml",
            let part = attributes["PartName"], part.hasPrefix("/"), !part.contains("\\"),
            !part.split(separator: "/").contains("..")
        {
            mainParts.append(String(part.dropFirst()))
        }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        depth -= 1
    }
}
private final class WordBodyParser: BoundedWordXML {
    static let namespaces: Set<String> = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://purl.oclc.org/ooxml/wordprocessingml/main",
    ]
    var documentFound = false, bodyFound = false, output = "", bytes = 0
    var bodyDepth: Int?, skipDepth: Int?, textDepth: Int?, runDepth: Int?, hiddenRun: Int?
    func append(_ text: String, parser: XMLParser) {
        bytes += text.utf8.count
        guard bytes <= TextFiles.maximumBytes + 1 else {
            fail(parser, "Extracted Word text exceeds the 10 MiB buffer import limit.")
            return
        }
        output += text
    }
    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        guard begin(parser) else { return }
        guard let namespaceURI, Self.namespaces.contains(namespaceURI) else { return }
        if depth == 1, name == "document" { documentFound = true }
        if documentFound, name == "body", depth == 2 {
            bodyDepth = depth
            bodyFound = true
        }
        guard bodyDepth != nil, skipDepth == nil else { return }
        if ["del", "moveFrom", "drawing", "pict", "object", "txbxContent", "altChunk"].contains(name) {
            skipDepth = depth
            return
        }
        if name == "r" {
            runDepth = depth
            hiddenRun = nil
        }
        if ["vanish", "webHidden"].contains(name), let runDepth {
            let value = attributes.first(where: { $0.key == "val" || $0.key.hasSuffix(":val") })?.value.lowercased()
            if !["0", "false", "off"].contains(value ?? "1") { hiddenRun = runDepth }
        }
        guard hiddenRun == nil else { return }
        guard runDepth != nil else { return }
        if name == "t" { textDepth = depth }
        if name == "tab" { append("\t", parser: parser) }
        if name == "br" || name == "cr" { append("\n", parser: parser) }
        if name == "noBreakHyphen" { append("\u{2011}", parser: parser) }
        if name == "softHyphen" { append("\u{00AD}", parser: parser) }
    }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let text = String(data: data, encoding: .utf8) {
            self.parser(parser, foundCharacters: text)
        } else {
            fail(parser, "Invalid Word text encoding.")
        }
    }
    func parser(_ parser: XMLParser, foundCharacters text: String) {
        if textDepth != nil, skipDepth == nil, hiddenRun == nil { append(text, parser: parser) }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        guard let namespaceURI, Self.namespaces.contains(namespaceURI) else { return }
        if skipDepth == depth {
            skipDepth = nil
            return
        }
        guard skipDepth == nil else { return }
        if textDepth == depth { textDepth = nil }
        if hiddenRun == depth { hiddenRun = nil }
        if runDepth == depth { runDepth = nil }
        if bodyDepth != nil {
            if name == "p" { append("\n", parser: parser) }
            if name == "tc" {
                if output.unicodeScalars.last?.value == 10 {
                    output.unicodeScalars.removeLast()
                    bytes -= 1
                }
                append("\t", parser: parser)
            }
            if name == "tr" {
                if output.unicodeScalars.last?.value == 9 {
                    output.unicodeScalars.removeLast()
                    bytes -= 1
                }
                append("\n", parser: parser)
            }
        }
        if bodyDepth == depth { bodyDepth = nil }
    }
}
