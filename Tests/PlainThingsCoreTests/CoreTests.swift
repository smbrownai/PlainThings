import XCTest
import UniformTypeIdentifiers
import CoreGraphics
import CoreText
@testable import PlainThingsCore

@MainActor
final class PersistenceTests: XCTestCase {
    private func temporary() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }; return url
    }
    func testBlockNormalizationKeepsOrderedOffsetsAndRepairsInvalidInput() {
        var note = NoteBuffer(text: "🌍\nB\nC\n")
        note.setBlockBreaks([2, 4, 6])
        XCTAssertEqual(note.blockBreaks, [2, 4, 6])
        XCTAssertGreaterThanOrEqual(note.schemaVersion, 4)
        note.setBlockBreaks([6, 2, 2, -1, 4, 8, 3])
        XCTAssertEqual(note.blockBreaks, [2, 4, 6])
        note.setBlockBreaks([1, 3, 7])
        XCTAssertNil(note.blockBreaks)
        note.setBlockBreaks([])
        XCTAssertNil(note.blockBreaks)
    }

    func testGroupedSidebarPreservesPinAndGroupOrdering() {
        let first = NoteBuffer(title: "B", text: "1", hashtags: ["work"])
        let second = NoteBuffer(title: "A", text: "2", hashtags: ["work", "home"])
        let third = NoteBuffer(title: "C", text: "3")
        let notes = [first, second, third]
        for order in SidebarOrder.allCases {
            let pins = [second.id, UUID(), first.id]
            let grouped = order.rows(notes, pins: pins, grouped: true)
            XCTAssertEqual(grouped.pinned, [second, first])
            XCTAssertEqual(grouped.others, order.rows(notes, pins: []).others)
            XCTAssertEqual(order.rows(notes, pins: pins).others, [third])
        }
    }

    func testBackgroundSearchPreservesTagsAndLiteralSwitcherQueries() async throws {
        let tagged = NoteBuffer(title: "Review", text: "Budget", hashtags: ["work"])
        let literal = NoteBuffer(text: "#work budget")
        let notes = [literal, tagged]
        let ids = try await BufferFilter("#WORK budget").matchingIDs(in: notes)
        XCTAssertEqual(ids, [tagged.id])
        let raw = try await BufferFilter("#work", literal: true).matchingIDs(in: notes)
        XCTAssertEqual(raw, [literal.id])
        let cancelled = Task { @MainActor in try await BufferFilter("budget").matchingIDs(in: notes) }
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Published cancelled results") }
        catch is CancellationError {}
    }

    func testBlocksRoundTripAndStayOutOfPlainText() async throws {
        let note = NoteBuffer(text: "🌍\n\nnext", blockBreaks: [3])
        let root = try temporary()
        let store = BufferStore(root: root)
        try await store.save(note)
        let loaded = try await store.load()
        XCTAssertEqual(loaded.buffers.first, note)
        let content = try JSONDecoder().decode(VersionContent.self, from: JSONEncoder().encode(VersionContent(note)))
        XCTAssertEqual(content.blockBreaks, [3])
        XCTAssertEqual(content.text, "🌍\n\nnext")
        let fromDrive = try DriveChange(id: note.id, content: content).updated(nil)
        XCTAssertEqual(fromDrive.blockBreaks, [3])
        XCTAssertEqual(BufferBlocks.replacing(NSRange(location: 2, length: 0), length: 3, breaks: [3]), [6])
    }

    func testBufferHashtagsPersistFilterGroupAndSyncAsMetadata() async throws {
        let store = BufferStore(root: try temporary())
        let note = NoteBuffer(title: "Review", text: "budget\nnext", language: .markdown,
                              blockBreaks: [6], hashtags: ["#Planning", "planning", "Faculty"])
        let untagged = NoteBuffer(text: "#planning")
        XCTAssertEqual(note.hashtags, ["faculty", "planning"])
        XCTAssertEqual(note.schemaVersion, 5)
        XCTAssertEqual(untagged.schemaVersion, 1)
        XCTAssertTrue(BufferFilter("#PLANNING #faculty budget").matches(note))
        XCTAssertFalse(BufferFilter("#plan").matches(note))
        XCTAssertFalse(BufferFilter("#planning").matches(untagged))
        let groups = BufferHashtags.groups(in: [note, untagged])
        XCTAssertEqual(groups.map(\.title), ["#faculty", "#planning", "Untagged"])
        XCTAssertEqual(groups.map { $0.notes.map(\.id) }, [[note.id], [note.id], [untagged.id]])
        try await store.save(note)
        let loaded = try await store.load()
        XCTAssertEqual(loaded.buffers.first, note)
        let content = try JSONDecoder().decode(VersionContent.self, from: JSONEncoder().encode(VersionContent(note)))
        let synced = try DriveChange(id: note.id, content: content).updated(nil)
        XCTAssertEqual(synced.hashtags, note.hashtags)
        XCTAssertEqual(synced.text, "budget\nnext")
        XCTAssertEqual(synced.blockBreaks, [6])
        XCTAssertEqual(synced.language, .markdown)
        var removed = note
        removed.setHashtags([])
        let updated = try DriveChange(id: note.id, content: VersionContent(removed)).updated(note)
        XCTAssertNil(updated.hashtags)
        XCTAssertEqual(updated.contentRevision, note.contentRevision)
    }

    func testDelimitedPreviewQuotesEmptyCellsAndLineEndings() throws {
        let csv = "\u{feff}name,notes,\r\nZoë,\"one, two\r\nthree \"\"🌍\"\"\",\rsolo\n\n"
        let parsed = try DelimitedTable(csv, delimiter: 44)
        XCTAssertEqual(parsed.rows, [["name", "notes", ""], ["Zoë", "one, two\r\nthree \"🌍\"", ""], ["solo"], [""]])
        XCTAssertEqual(parsed.columnCount, 3)
        XCTAssertEqual(parsed.rowCount, 4)
        XCTAssertEqual(try DelimitedTable("a\t\"b\tc\"\t", delimiter: 9).rows, [["a", "b\tc", ""]])
        XCTAssertTrue(try DelimitedTable("", delimiter: 44).rows.isEmpty)
        XCTAssertThrowsError(try DelimitedTable("a,\"unfinished", delimiter: 44))
        XCTAssertThrowsError(try DelimitedTable("\"done\"extra", delimiter: 9))
    }

    func testDelimitedPreviewCanReachLastRowAndColumn() throws {
        let line = (0...24).map(String.init).joined(separator: ",")
        let text = Array(repeating: line, count: 101).joined(separator: "\n")
        let page = try DelimitedTable(text, delimiter: 44, rowPage: 1, columnPage: 1)
        XCTAssertEqual(page.rowCount, 101)
        XCTAssertEqual(page.columnCount, 25)
        XCTAssertEqual(page.rows, [["24"]])
    }

    func testNewTypesPersistForWholeBufferAndHighlight() async throws {
        let store = BufferStore(root: try temporary())
        for language: Language in [.csv, .tsv, .yaml, .sql] {
            var note = NoteBuffer(text: "alpha\nbeta", blockBreaks: [5])
            note.language = language
            XCTAssertEqual(note.schemaVersion, 6)
            try await store.save(note)
            let loaded = try await store.load()
            XCTAssertEqual(loaded.buffers.first { $0.id == note.id }, note)
        }
        let sql = "SELECT 'can''t' FROM notes -- example"
        let tokens = SyntaxHighlighter.tokens(in: sql, language: .sql)
        XCTAssertEqual(tokens.map { (sql as NSString).substring(with: $0.range) }, ["SELECT", "'can''t'", "FROM", "-- example"])
        let yaml = "enabled: true # setting"
        XCTAssertEqual(SyntaxHighlighter.tokens(in: yaml, language: .yaml).map(\.kind), [.keyword, .keyword, .comment])
    }

    func testHTMLDisplayCopyPreservesMarkupAndDisablesEditing() throws {
        let source = "<!doctype html><style>p { color: blue }</style><p contenteditable>Résumé 🌍</p><textarea>sample</textarea><a href='next.html'>Next</a><script>unused()</script>"
        let display = try HTMLPreviewDocument.render(source)
        XCTAssertTrue(display.contains("color: blue"))
        XCTAssertTrue(display.contains("<p>Résumé 🌍</p>"))
        XCTAssertTrue(display.contains("<textarea disabled"))
        XCTAssertTrue(display.contains("<a>Next</a>"))
        XCTAssertFalse(display.contains("unused()"))
        XCTAssertFalse(display.contains("contenteditable"))
    }
    func testWebBufferTypesAndHighlighting() async throws {
        let store = BufferStore(root: try temporary())
        let examples: [(Language, String, String, [SyntaxToken.Kind])] = [
            (.html, "htm", "<p class='example'>Hello</p><!--note-->", [.keyword, .code, .string, .keyword, .keyword, .keyword, .comment]),
            (.javascript, "cjs", "const value = `name`; // note", [.keyword, .string, .comment]),
            (.typescript, "mts", "interface Row { value: number }", [.keyword, .keyword]),
            (.css, "css", ".name { font-size: 12px; } /* note */", [.code, .keyword, .number, .comment]),
            (.toml, "toml", "[project]\nenabled = true # note", [.heading, .keyword, .keyword, .comment])
        ]
        for (language, ext, source, kinds) in examples {
            XCTAssertEqual(Language.fromExtension(ext.uppercased()), language)
            let note = NoteBuffer(text: source + "\nnext", language: language, blockBreaks: [source.utf16.count])
            XCTAssertEqual(note.schemaVersion, 7)
            try await store.save(note)
            let loaded = try await store.load()
            XCTAssertEqual(loaded.buffers.first { $0.id == note.id }, note)
            XCTAssertEqual(SyntaxHighlighter.tokens(in: source, language: language).map(\.kind), kinds)
        }
    }

    func testAdditionalBufferFormats() async throws {
        let examples: [(Language, String, String, [SyntaxToken.Kind])] = [
            (.xml, "plist", "<p:key a='1'><!--x--><![CDATA[<x/>]]></p:key>", [.keyword, .code, .string, .keyword, .comment, .string, .keyword, .keyword]),
            (.log, "log", "2026-12-20T09:00:00Z WARN example", [.number, .keyword]),
            (.diff, "patch", "@@ -1 +1 @@\n-old\n+new", [.heading, .keyword, .string]),
            (.ini, "ini", "; note\n[section]\nname=value", [.comment, .heading, .keyword, .string]),
            (.jsonLines, "ndjson", "true\n42", [.keyword, .number]),
            (.jsx, "jsx", "return <Box label='Go' count={2}/>;", [.keyword, .keyword, .code, .string, .code, .number, .keyword]),
            (.tsx, "tsx", "type N = number; const el = <Box>{true}</Box>", [.keyword, .keyword, .keyword, .keyword, .keyword, .keyword, .keyword, .keyword])
        ]
        let store = BufferStore(root: try temporary())
        for (language, ext, source, kinds) in examples {
            XCTAssertEqual(Language.fromExtension(ext.uppercased()), language)
            XCTAssertEqual(SyntaxHighlighter.tokens(in: source, language: language).map(\.kind), kinds, ext)
            let note = NoteBuffer(text: source + "\n", language: language, blockBreaks: [source.utf16.count])
            XCTAssertEqual(note.schemaVersion, 8)
            try await store.save(note)
            let loaded = try await store.load()
            XCTAssertEqual(loaded.buffers.first { $0.id == note.id }, note)
        }
    }

    func testJSONLinesChecksPhysicalLinesAndScalarRecords() throws {
        let source = "null\r\n{\"name\":\"é🌍\"}\n\n[1,]\n1 2\n\"a\\nb\"\n42\n"
        let report = try JSONFormatter.validateLines(source)
        XCTAssertEqual(report.count, 7)
        XCTAssertEqual(report.invalidLines, IndexSet(3...5))
        XCTAssertEqual(try JSONFormatter.validateLines("").count, 0)
        XCTAssertEqual(try JSONFormatter.validateLines(" \n").invalidLines, IndexSet(integer: 1))
    }

    func testPDFAndRTFImportAsPlainText() throws {
        let root = try temporary()
        let rtf = root.appendingPathComponent("Styled.RTF")
        try Data(#"{\rtf1\ansi First \b bold\b0  paragraph.}"#.utf8).write(to: rtf)
        XCTAssertEqual(try DocumentImport.read(rtf).text, "First bold paragraph.")
        XCTAssertEqual(try DocumentImport.read(rtf).language, .plainText)
        let pdf = root.appendingPathComponent("Pages.PDF")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        for value in ["Page one", "Page two"] {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 20, y: 100)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 12, nil)
            ]))
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        let document = try DocumentImport.read(pdf)
        XCTAssertEqual(document.language, .plainText)
        XCTAssertTrue(document.text.contains("Page one\nPage two"))
        for url in [pdf, rtf] {
            XCTAssertTrue(DocumentImport.supportsDrop(url))
            try Data("ordinary text".utf8).write(to: url)
            XCTAssertThrowsError(try DocumentImport.read(url))
        }
    }

    func testFilenameRecognitionForOpenAndDrop() throws {
        let root = try temporary()
        let examples: [(Language, [String])] = [
            (.xml, ["diagram.SVG", "schema.xsd", "transform.xsl"]),
            (.json, ["places.geojson", "notes.IPYNB"]),
            (.shell, [".bashrc", ".bash_profile", ".bash_login", ".profile", ".zshrc", ".zshenv", ".zprofile", ".zlogin", ".kshrc", "config.fish", "bash.bashrc"]),
            (.plainText, [".env", ".env.local", ".env.production.local", ".env.json", ".env.pdf", "development.env"])
        ]
        let data = Data("sample 🌍\r\n".utf8)
        XCTAssertEqual(Language.allCases.count, 22)
        XCTAssertTrue(DocumentImport.allowedContentTypes.contains(.data))
        for (language, names) in examples {
            for name in names {
                let url = root.appendingPathComponent(name)
                try data.write(to: url)
                XCTAssertTrue(DocumentImport.supportsDrop(url), name)
                let result = try DocumentImport.read(url)
                XCTAssertEqual(result.language, language, name)
                XCTAssertEqual(Data(result.text.utf8), data, name)
                if name.hasPrefix(".") { XCTAssertEqual(result.title, name) }
            }
        }
        for name in [".environment", ".zshrc.backup", ".bash_history", "unrelated.unknown"] {
            XCTAssertFalse(DocumentImport.supportsDrop(root.appendingPathComponent(name)), name)
        }
        let binary = root.appendingPathComponent(".env")
        try Data([0, 255]).write(to: binary)
        XCTAssertThrowsError(try DocumentImport.read(binary))
    }

    func testPickerAndDropsSupportEveryEditorLanguage() throws {
        let root = try temporary()
        let source = Data("é🌍\r\n  text\n".utf8)
        for language in Language.allCases {
            for ext in language.importExtensions {
                let url = root.appendingPathComponent("Sample.\(ext.uppercased())")
                let type = try XCTUnwrap(UTType(filenameExtension: ext))
                XCTAssertTrue(DocumentImport.allowedContentTypes.contains(type), ext)
                XCTAssertTrue(DocumentImport.supportsDrop(url), ext)
                try source.write(to: url)
                let document = try DocumentImport.read(url)
                XCTAssertEqual(document.language, language, ext)
                XCTAssertEqual(document.title, "Sample")
                XCTAssertEqual(Data(document.text.utf8), source)
                XCTAssertEqual(try Data(contentsOf: url), source)
            }
        }
        XCTAssertTrue(DocumentImport.supportsDrop(root.appendingPathComponent("Example.docx")))
        XCTAssertTrue(DocumentImport.supportsDrop(root.appendingPathComponent("Example.pdf")))
        XCTAssertFalse(DocumentImport.supportsDrop(try XCTUnwrap(URL(string: "https://example.org/sample.swift"))))
    }

    func testRoundTripAndOutOfOrderSave() async throws {
        let store = BufferStore(root: try temporary())
        var note = NoteBuffer(title: "Notes", text: "🌍 hello", language: .swift)
        let older = note
        note.text = "newest"; note.touch(content: true)
        note.messages = [.init(role: "user", text: "question", provider: .claude, model: "test")]
        try await store.save(note); try await store.save(older)
        let loaded = try await store.load()
        XCTAssertEqual(loaded.buffers, [note]); XCTAssertTrue(loaded.notices.isEmpty)
    }
    func testRecoveryPreservesDamagedDocument() async throws {
        let root = try temporary(); let store = BufferStore(root: root)
        var note = NoteBuffer(text: "first saved")
        try await store.save(note); note.text = "second saved"; note.touch(content: true); try await store.save(note)
        let path = root.appendingPathComponent("Buffers/\(note.id).json")
        try Data("broken".utf8).write(to: path)
        await store.closeProtectedLibrary()
        let result = try await BufferStore(root: root).load()
        XCTAssertEqual(result.buffers.first?.text, "first saved"); XCTAssertEqual(result.notices.count, 1)
        let evidence = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Recovery").path)
        XCTAssertEqual(evidence.count, 1)
    }
    func testFutureSchemaIsNeverOverwritten() async throws {
        let root = try temporary(); let store = BufferStore(root: root)
        var note = NoteBuffer(text: "preserve"); try await store.save(note)
        note.touch(); try await store.save(note)
        let url = root.appendingPathComponent("Buffers/\(note.id).json")
        let future = Data("{\"schemaVersion\":99}".utf8); try future.write(to: url)
        let result = try await BufferStore(root: root).load()
        XCTAssertTrue(result.buffers.isEmpty); XCTAssertEqual(try Data(contentsOf: url), future)
    }
    func testDeleteRejectsLateAutosaveAndRestores() async throws {
        let store = BufferStore(root: try temporary()); var note = NoteBuffer(text: "keep me")
        try await store.save(note); try await store.delete(note)
        note.touch(); try await store.save(note)
        let live = try await store.load(); XCTAssertTrue(live.buffers.isEmpty)
        let deleted = try await store.deleted(); XCTAssertEqual(deleted.count, 1)
        try await store.restore(deleted[0]); let restored = try await store.load()
        XCTAssertEqual(restored.buffers.first?.text, "keep me")
    }
    func testHistoryClearRemovesRecoveryTranscripts() async throws {
        let root = try temporary(); let store = BufferStore(root: root)
        var note = NoteBuffer(text: "buffer stays")
        note.messages = [.init(role: "user", text: "secret-transcript", provider: .openAI, model: "test")]
        try await store.save(note); note.touch(); try await store.save(note)
        note.messages = []; note.touch(); try await store.clearHistory(note)
        for item in try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("Buffers"), includingPropertiesForKeys: nil) {
            let data = try String(contentsOf: item, encoding: .utf8)
            XCTAssertFalse(data.contains("secret-transcript")); XCTAssertTrue(data.contains("buffer stays"))
        }
    }
    func testWriteFailureIsThrown() async throws {
        let root = try temporary().appendingPathComponent("not-a-directory")
        try Data("occupied".utf8).write(to: root)
        do { try await BufferStore(root: root).save(NoteBuffer()); XCTFail("Expected an error") } catch { }
    }
    func testTenMiBPersistence() async throws {
        let store = BufferStore(root: try temporary())
        let note = NoteBuffer(text: String(repeating: "0123456789", count: 1_048_576))
        let start = Date(); try await store.save(note); let result = try await store.load()
        XCTAssertEqual(result.buffers.first?.text.utf8.count, 10 * 1024 * 1024)
        print("10 MiB save and reload: \(Date().timeIntervalSince(start)) seconds")
    }
}

final class TextSafetyTests: XCTestCase {
    func testJSONPreservesNumericLexemesAndEscapes() throws {
        let input = #"{"n":123456789012345678901234567890,"e":1e999,"s":"\u0041","a":[true,null,-0.00]}"#
        let output = try JSONFormatter.format(input)
        XCTAssertTrue(output.contains("123456789012345678901234567890"))
        XCTAssertTrue(output.contains("1e999")); XCTAssertTrue(output.contains(#""\u0041""#)); XCTAssertTrue(output.contains("-0.00"))
        XCTAssertEqual(try JSONFormatter.format(output), output)
    }
    func testJSONRejectsInvalidWithoutProducingOutput() {
        for input in ["{", "[1,]", "{\"a\":1,}", "01", "true false", "NaN", "\"unterminated", "[.1]", "{a: 1}", "\"\\x\""] {
            XCTAssertThrowsError(try JSONFormatter.format(input), "Accepted \(input)")
        }
    }
    func testSnapshotUsesUTF16AndRejectsStaleSource() throws {
        var note = NoteBuffer(text: "🌍hello")
        let snapshot = SourceSnapshot(buffer: note, range: NSRange(location: 2, length: 5))
        XCTAssertEqual(try snapshot.replacing(in: note, with: "world"), "🌍world")
        note.text = "changed"; note.touch(content: true)
        XCTAssertThrowsError(try snapshot.replacing(in: note, with: "world"))
        XCTAssertThrowsError(try snapshot.replacing(in: NoteBuffer(text: "🌍hello"), with: "x"))
    }
    func testTextFilesRejectImagesAndBadEncoding() throws {
        XCTAssertThrowsError(try TextFiles.decode(Data([0x89, 0x50, 0x4e, 0x47, 0x00])))
        XCTAssertThrowsError(try TextFiles.decode(Data([0xff, 0xfe])))
        XCTAssertEqual(try TextFiles.decode(Data("é🌍".utf8)), "é🌍")
        XCTAssertEqual(Language.fromExtension("YML"), .yaml)
    }
}

final class AIWireTests: XCTestCase {
    func testRequestFiltersOtherProviderAndIncompleteMessages() throws {
        let messages: [ChatMessage] = [
            .init(role: "user", text: "other-provider-private", provider: .claude, model: "x"),
            .init(role: "assistant", text: "partial", provider: .openAI, model: "x", complete: false),
            .init(role: "user", text: "hello", provider: .openAI, model: "x")
        ]
        let request = try AIRequest(provider: .openAI, model: "test", key: "test-key", messages: messages).urlRequest()
        let body = try XCTUnwrap(request.httpBody); let text = String(decoding: body, as: UTF8.self)
        XCTAssertFalse(text.contains("other-provider-private")); XCTAssertFalse(text.contains("partial")); XCTAssertFalse(text.contains("test-key"))
        XCTAssertTrue(text.contains("hello")); XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
    }
    func testClaudeAuthenticationAndWorkspace() throws {
        let request = try AIRequest(provider: .claude, model: "test", key: "claude-key", messages: [], workspaceID: "wrkspc_test").urlRequest()
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-workspace-id"), "wrkspc_test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "claude-key")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }
    func testSSEMultilineAndProviderEvents() throws {
        var parser = AIEventParser()
        XCTAssertTrue(try parser.consume(line: ": comment").isEmpty)
        _ = try parser.consume(line: "data: {\"type\":\"response.output_text.delta\",")
        _ = try parser.consume(line: "data: \"delta\":\"🌍\"}")
        XCTAssertEqual(try parser.consume(line: ""), [.text("🌍")])
        _ = try parser.consume(line: #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"hello"}}"#)
        XCTAssertEqual(try parser.consume(line: ""), [.text("hello")])
        _ = try parser.consume(line: #"data: {"type":"message_stop"}"#)
        XCTAssertEqual(try parser.consume(line: ""), [.completed])
    }
    func testStreamErrorsAfterSuccessfulHTTPAreErrors() throws {
        for kind in ["error", "response.failed", "response.incomplete"] {
            var parser = AIEventParser(); _ = try parser.consume(line: "data: {\"type\":\"\(kind)\"}")
            XCTAssertThrowsError(try parser.consume(line: ""))
        }
        var parser = AIEventParser(); _ = try parser.consume(line: #"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"}}"#)
        XCTAssertThrowsError(try parser.consume(line: ""))
    }
}

private actor MockHTTP: HTTPTransport {
    var responses: [(Int, Data)]
    var requests: [URLRequest] = []
    init(_ responses: [(Int, String)]) { self.responses = responses.map { ($0.0, Data($0.1.utf8)) } }
    func data(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !responses.isEmpty else { throw PlainError("Unexpected request") }
        let next = responses.removeFirst()
        return (next.1, HTTPURLResponse(url: request.url!, statusCode: next.0, httpVersion: nil, headerFields: nil)!)
    }
    func recorded() -> [URLRequest] { requests }
}

@MainActor
final class GitHubTests: XCTestCase {
    private let file = #"{"type":"file","sha":"b6fc4c620b67d95f953a5c1c1230aaab5db5a1b0","encoding":"base64","content":"aGVsbG8=","size":5}"#
    func testRepositoryConflictNeverSendsWrite() async throws {
        let mock = MockHTTP([(200, file)]); let client = GitHubClient(token: "test", transport: mock)
        let binding = RemoteBinding(kind: .repository, repository: "owner/repo", branch: "notes/branch", path: "folder/a.txt", version: "stale-sha")
        do { _ = try await client.writeRepository(text: "local", binding: binding, message: "update"); XCTFail("Expected conflict") }
        catch let error as HTTPFailure { XCTAssertEqual(error.status, 409) }
        let requests = await mock.recorded(); XCTAssertEqual(requests.count, 1); XCTAssertEqual(requests.first?.httpMethod, "GET")
        XCTAssertTrue(requests[0].url!.absoluteString.contains("ref=notes/branch"))
    }
    func testRepositoryWriteIncludesExpectedSHAAndBranch() async throws {
        let mock = MockHTTP([(200, file), (200, #"{"content":{"path":"a.txt","sha":"c2c027fec1a7e09465dfb6b80e9f9e4c3d63a2b5"}}"#)])
        let client = GitHubClient(token: "test", transport: mock)
        let binding = RemoteBinding(kind: .repository, repository: "owner/repo", branch: "notes", path: "a.txt", version: "b6fc4c620b67d95f953a5c1c1230aaab5db5a1b0")
        let result = try await client.writeRepository(text: "local", binding: binding, message: "update")
        XCTAssertEqual(result.version, "c2c027fec1a7e09465dfb6b80e9f9e4c3d63a2b5")
        let requests = await mock.recorded(); let body = try JSONSerialization.jsonObject(with: requests[1].httpBody!) as! [String: String]
        XCTAssertEqual(body["sha"], "b6fc4c620b67d95f953a5c1c1230aaab5db5a1b0"); XCTAssertEqual(body["branch"], "notes")
        XCTAssertEqual(body["content"], Data("local".utf8).base64EncodedString())
    }
    func testExistingUnlinkedFileCannotBeOverwritten() async throws {
        let mock = MockHTTP([(200, file)])
        do {
            _ = try await GitHubClient(token: "test", transport: mock).writeRepository(text: "x", binding: .init(kind: .repository, repository: "a/b", path: "a.txt", version: ""), message: "x")
            XCTFail("Expected conflict")
        } catch { }
        let requests = await mock.recorded(); XCTAssertEqual(requests.count, 1)
    }
    func testGistUpdateChangesOnlyChosenFile() async throws {
        let gist = #"{"id":"abc123","public":false,"files":{"a.txt":{"filename":"a.txt","content":"old"},"b.txt":{"filename":"b.txt","content":"untouched"}}}"#
        let mock = MockHTTP([(200, gist), (200, gist.replacingOccurrences(of: "old", with: "new"))])
        let binding = RemoteBinding(kind: .gist, path: "a.txt", gistID: "abc123", version: GitHubClient.digest("old"))
        _ = try await GitHubClient(token: "test", transport: mock).updateGist(text: "new", binding: binding)
        let requests = await mock.recorded(); let body = String(decoding: requests[1].httpBody!, as: UTF8.self)
        XCTAssertTrue(body.contains("a.txt")); XCTAssertFalse(body.contains("b.txt")); XCTAssertFalse(body.contains("public"))
    }
    func testGistConflictAndUntrustedRawHost() async throws {
        let gist = #"{"id":"abc","public":false,"files":{"a.txt":{"filename":"a.txt","content":"remote"}}}"#
        let mock = MockHTTP([(200, gist)])
        do {
            _ = try await GitHubClient(token: "test", transport: mock).updateGist(text: "local", binding: .init(kind: .gist, path: "a.txt", gistID: "abc", version: "old"))
            XCTFail("Expected conflict")
        } catch { }
        let requests = await mock.recorded(); XCTAssertEqual(requests.count, 1)
        let malicious = #"{"id":"abc","public":false,"files":{"a.txt":{"filename":"a.txt","truncated":true,"raw_url":"https://example.com/steal"}}}"#
        let unsafe = MockHTTP([(200, malicious)])
        do { _ = try await GitHubClient(token: "secret", transport: unsafe).readGist(id: "abc", filename: "a.txt"); XCTFail("Expected host rejection") } catch { }
        let unsafeRequests = await unsafe.recorded(); XCTAssertEqual(unsafeRequests.count, 1)
    }
}

extension PersistenceTests {
    func testWriterLeaseAndStaleSave() async throws {
        let root = try temporary(), note = NoteBuffer(text: "first")
        let writer = BufferStore(root: root), other = BufferStore(root: root)
        try await writer.beginWriting()
        do { try await other.save(note); XCTFail("Concurrent save") } catch {}
        var newer = note
        newer.touch()
        try await writer.save(newer)
        let accepted = try await writer.save(note)
        XCTAssertFalse(accepted)
        await writer.closeProtectedLibrary()
        try await other.beginWriting()
    }
    func testHistoryCleanupResumes() async throws {
        let root = try temporary()
        let store = BufferStore(root: root, failureInjector: { stage, _ in
            if stage == .clearHistoryCopies { throw PlainError("Interrupted") }
        })
        var note = NoteBuffer(text: "note")
        note.messages = [.init(role: "user", text: "prior", provider: .claude, model: "fixture")]
        try await store.save(note)
        note.messages = []; note.touch()
        do { try await store.clearHistory(note); XCTFail("Expected interruption") } catch {}
        await store.closeProtectedLibrary()
        let result = try await BufferStore(root:root).load()
        XCTAssertTrue(result.buffers.first?.messages.isEmpty == true)
        let copy = root.appendingPathComponent("Buffers/\(note.id).json.previous")
        XCTAssertTrue(try JSONDecoder().decode(NoteBuffer.self, from:Data(contentsOf:copy)).messages.isEmpty)
    }
    func testBoundedMultilineFrameAndPrivateTransport() throws {
        var parser = AIEventParser()
        let line = "data: " + String(repeating:"a", count: 1048576)
        for _ in 0..<3 { _ = try parser.consume(line:line) }
        XCTAssertThrowsError(try parser.consume(line:line))
        let config = PrivateHTTP.session.configuration
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertNil(config.httpCookieStorage)
    }
}

extension GitHubTests {
    func testUnchangedPatchResponseDoesNotAdvanceLink() async throws {
        let old = #"{"id":"abc","public":false,"files":{"a.txt":{"filename":"a.txt","content":"old"}}}"#
        let mock = MockHTTP([(200,old),(200,old)])
        let original = RemoteBinding(kind:.gist,path:"a.txt",gistID:"abc",version:GitHubClient.digest("old"))
        do { _ = try await GitHubClient(token:"fixture",transport:mock).updateGist(text:"changed",binding:original); XCTFail("Accepted stale response") } catch {}
        let requests = await mock.recorded()
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.first?.cachePolicy, .reloadIgnoringLocalCacheData)
    }
}
