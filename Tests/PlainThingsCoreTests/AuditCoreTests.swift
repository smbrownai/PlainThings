import XCTest
@testable import PlainThingsCore

final class SyntaxAndMarkdownTests: XCTestCase {
    func testStringsShieldCommentMarkersInEveryCodeFormat() {
        for (language, source, quoted, comment) in [
            (Language.swift, "let url = \"https://example.com/#part\" // real", "\"https://example.com/#part\"", "// real"),
            (.python, "name = \"# heading\" # real", "\"# heading\"", "# real"),
            (.shell, "name='literal # text' # real", "'literal # text'", "# real")
        ] {
            let tokens = SyntaxHighlighter.tokens(in: source, language: language)
            let stringRange = (source as NSString).range(of: quoted); let commentRange = (source as NSString).range(of: comment)
            XCTAssertTrue(tokens.contains(.init(stringRange, .string))); XCTAssertTrue(tokens.contains(.init(commentRange, .comment)))
            for token in tokens where token.kind == .comment { XCTAssertEqual(NSIntersectionRange(token.range, stringRange).length, 0) }
        }
        let json = #"{"url":"https://example.com/#fragment","flag":true,"n":12}"#
        let tokens = SyntaxHighlighter.tokens(in: json, language: .json)
        XCTAssertFalse(tokens.contains { $0.kind == .comment }); XCTAssertTrue(tokens.contains { $0.kind == .keyword }); XCTAssertTrue(tokens.contains { $0.kind == .number })
        XCTAssertFalse(SyntaxHighlighter.tokens(in: "# Heading\n`code`", language: .markdown).isEmpty)
        XCTAssertTrue(SyntaxHighlighter.tokens(in: "# text", language: .plainText).isEmpty)
    }
    func testMultilineRawStringsAndNestedCommentsStayDisjoint() {
        let swift = "let s = #\"https://a/\\\"#\"\n/* outer /* nested */ still */\nlet n = 1"
        let tokens = SyntaxHighlighter.tokens(in: swift, language: .swift)
        XCTAssertEqual(tokens.filter { $0.kind == .comment }.count, 1)
        let python = "s = \"\"\"first # literal\nsecond # literal\"\"\" # actual"
        let result = SyntaxHighlighter.tokens(in: python, language: .python)
        XCTAssertEqual(result.filter { $0.kind == .comment }.count, 1)
        XCTAssertEqual(result.filter { $0.kind == .string }.count, 1)
        for pair in zip(result, result.dropFirst()) { XCTAssertLessThanOrEqual(NSMaxRange(pair.0.range), pair.1.range.location) }
        XCTAssertTrue(SyntaxHighlighter.tokens(in: String(repeating: "#", count: 200_000), language: .swift).isEmpty)
    }
    func testParagraphsOrderedAndNestedListsQuotesAndFences() {
        let source = "Hello\nworld\n\n3. First\n   - Child\n     - Grandchild\n4. Second\n\n> Quote\n> continuation\n\n~~~swift\n![literal](https://example.com/x.png)\n~~~"
        let blocks = MarkdownDocument.parse(source)
        XCTAssertEqual(blocks.first, .paragraph("Hello world"))
        guard case .list(let start, let items) = blocks[1] else { return XCTFail("Missing ordered list") }
        XCTAssertEqual(start, 3); XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0][0], .paragraph("First"))
        guard case .list(_, let children) = items[0][1] else { return XCTFail("Missing child list") }
        XCTAssertEqual(children[0][0], .paragraph("Child"))
        guard case .list(_, _) = children[0][1] else { return XCTFail("Missing grandchild list") }
        XCTAssertTrue(blocks.contains(.quote([.paragraph("Quote continuation")])))
        XCTAssertEqual(blocks.last, .code("![literal](https://example.com/x.png)"))
    }
    func testMarkdownImagesAndHTMLRemainLiteralWhileEmphasisAndLinksWork() throws {
        let image = "![alt](https://example.com/a(b).png)"
        let html = "<script>alert(1)</script>"
        let source = "**bold** \(image) \(html) [site](https://example.com)"
        let rendered = MarkdownDocument.inlineText(source)
        XCTAssertEqual(String(rendered.characters), "bold \(image) \(html) site")
        XCTAssertEqual(rendered.runs.compactMap(\.link), [URL(string: "https://example.com")!])
        let inlineCode = MarkdownDocument.inlineText("`<tag> ![a](b)`")
        XCTAssertEqual(String(inlineCode.characters), "<tag> ![a](b)")
    }
    func testLargeHighlightingIsBounded() {
        XCTAssertTrue(SyntaxHighlighter.tokens(in: String(repeating: "x", count: 300_000), language: .swift).isEmpty)
    }
}

final class EditTargetTests: XCTestCase {
    func testContextIndependentTargetsAndLegacyDecoding() throws {
        var note = NoteBuffer(text: "alpha beta 🌍")
        let targets = AIEditTargets(buffer: note, selection: NSRange(location: 6, length: 4))
        XCTAssertEqual(try targets.insertion.replacing(in: note, with: "X"), "alpha Xbeta 🌍")
        XCTAssertEqual(try targets.selection?.replacing(in: note, with: "X"), "alpha X 🌍")
        XCTAssertEqual(try targets.wholeBuffer.replacing(in: note, with: "X"), "X")
        XCTAssertTrue(targets.wholeBuffer.text.isEmpty); XCTAssertNotNil(targets.wholeBuffer.fingerprint)
        let legacy = SourceSnapshot(buffer: note, range: NSRange(location: 6, length: 4))
        let message = ChatMessage(role: "assistant", text: "old", provider: .claude, model: "test", source: legacy)
        let encoded = try JSONEncoder().encode(message)
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: encoded)
        XCTAssertNil(decoded.editTargets); XCTAssertNil(decoded.source?.fingerprint)
        XCTAssertEqual(try decoded.source?.replacing(in: note, with: "X"), "alpha X 🌍")
        note.text = "newer"; note.touch(content: true)
        XCTAssertThrowsError(try targets.wholeBuffer.replacing(in: note, with: "X"))
    }
    func testInvalidStaleSelectionIsClamped() {
        XCTAssertEqual(TextRange.clamped(NSRange(location: 99, length: 5), length: 4), NSRange(location: 4, length: 0))
        XCTAssertNil(AIEditTargets(buffer: NoteBuffer(text: "text"), selection: NSRange(location: 99, length: 5)).selection)
    }
    func testLiveRequestsCanEnforceSmallOutputLimit() throws {
        let request = try AIRequest(provider: .claude, model: "test", key: "fake", messages: [], maximumOutputTokens: 64).urlRequest()
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        XCTAssertEqual(body["max_tokens"] as? Int, 64)
        XCTAssertThrowsError(try AIRequest(provider: .claude, model: "test", key: "fake", messages: [], maximumOutputTokens: 0).urlRequest())
    }
}

private actor AuditHTTP: HTTPTransport {
    var responses: [(Int, Data)]; var requests: [URLRequest] = []
    init(_ values: [(Int, Data)]) { responses = values }
    func data(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request); guard !responses.isEmpty else { throw PlainError("Unexpected request") }
        let value = responses.removeFirst()
        return (value.1, HTTPURLResponse(url: request.url!, statusCode: value.0, httpVersion: nil, headerFields: nil)!)
    }
    func recorded() -> [URLRequest] { requests }
}

@MainActor final class GitHubAcceptanceTests: XCTestCase {
    func testFreshGistPullBypassesCacheOnAPIAndRawRequestsWithoutLeakingToken() async throws {
        let body = #"{"id":"abc123","public":false,"files":{"note.txt":{"filename":"note.txt","truncated":true,"raw_url":"https://gist.githubusercontent.com/owner/abc123/raw/revision/note.txt","size":6}}}"#
        let transport=AuditHTTP([(200,Data(body.utf8)),(200,Data("remote".utf8))])
        let remote=try await GitHubClient(token:"fixture-secret",transport:transport).readGist(id:"abc123",filename:"note.txt",fresh:true)
        XCTAssertEqual(remote.text,"remote")
        let requests=await transport.recorded();XCTAssertEqual(requests.count,2)
        for request in requests { XCTAssertEqual(request.cachePolicy,.reloadIgnoringLocalCacheData);XCTAssertEqual(request.value(forHTTPHeaderField:"Cache-Control"),"no-cache") }
        XCTAssertEqual(requests[0].value(forHTTPHeaderField:"Authorization"),"Bearer fixture-secret")
        XCTAssertNil(requests[1].value(forHTTPHeaderField:"Authorization"))
    }

    func testNewGistSendsReadableDescriptionAndPreservesSecretDefault() async throws {
        let mock = AuditHTTP([(201, Data(#"{"id":"new-id","public":false,"description":"Working notes","files":{"note.txt":{"filename":"note.txt","content":"synthetic"}}}"#.utf8))])
        let binding = try await GitHubClient(token: "fixture", transport: mock).createGist(text: "synthetic", filename: "note.txt", description: "Working notes", isPublic: false)
        XCTAssertEqual(binding.gistID, "new-id")
        let requests = await mock.recorded(), request = try XCTUnwrap(requests.first)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(request.httpMethod, "POST"); XCTAssertEqual(request.url?.path, "/gists")
        XCTAssertEqual(body["description"] as? String, "Working notes"); XCTAssertEqual(body["public"] as? Bool, false)
        XCTAssertEqual((body["files"] as? [String: [String: String]])?["note.txt"]?["content"], "synthetic")
    }

    func testRepositoryAndExistingGistVisibilityMustBeKnown() async throws {
        for (isPrivate, visibility) in [(false, "Public"), (true, "Private")] {
            let data = try JSONSerialization.data(withJSONObject: ["private": isPrivate, "full_name": "owner/repo"])
            let mock = AuditHTTP([(200, data)])
            let destination = try await GitHubClient(token: "fake", transport: mock).destination(for: .init(kind: .repository, repository: "owner/repo", path: "x.txt", version: ""))
            XCTAssertEqual(destination.visibility, visibility)
            let requests = await mock.recorded(); XCTAssertEqual(requests[0].url?.path, "/repos/owner/repo")
        }
        let mock = AuditHTTP([(200, Data(#"{"id":"abc","public":true,"files":{}}"#.utf8))])
        let destination = try await GitHubClient(token: "fake", transport: mock).destination(for: .init(kind: .gist, path: "x.txt", gistID: "abc", version: "x"))
        XCTAssertEqual(destination.visibility, "Public")
        let unknown = AuditHTTP([(200, Data("{}".utf8))])
        do { _ = try await GitHubClient(token: "fake", transport: unknown).destination(for: .init(kind: .repository, repository: "a/b", path: "x", version: "")); XCTFail("Unknown visibility must block a write") } catch { }
    }
    func testTruncatedFileDownloadNeverSendsTokenToRawHost() async throws {
        let body = #"{"id":"abc","public":false,"files":{"x.txt":{"filename":"x.txt","truncated":true,"raw_url":"https://gist.githubusercontent.com/a/abc/raw/x.txt","size":6}}}"#
        let mock = AuditHTTP([(200, Data(body.utf8)), (200, Data("🌍hi".utf8))])
        let result = try await GitHubClient(token: "sensitive", transport: mock).readGist(id: "abc", filename: "x.txt")
        XCTAssertEqual(result.text, "🌍hi")
        let requests = await mock.recorded(); XCTAssertNil(requests[1].value(forHTTPHeaderField: "Authorization"))
    }
    func testTruncatedGistListingAndBinaryContentsAreRejected() async throws {
        let mock = AuditHTTP([(200, Data(#"{"id":"abc","public":false,"files":{},"truncated":true}"#.utf8))])
        do { _ = try await GitHubClient(token: "fake", transport: mock).gist("abc"); XCTFail("Expected truncation error") } catch { }
        let binary = AuditHTTP([(200, Data(#"{"type":"file","sha":"a","encoding":"base64","content":"AAE=","size":2}"#.utf8))])
        do { _ = try await GitHubClient(token: "fake", transport: binary).readRepository(.init(kind: .repository, repository: "a/b", path: "x.txt", version: "")); XCTFail("Expected binary error") } catch { }
    }
    func testPermissionRateLimitAndServerErrorsArePreserved() async throws {
        for status in [401, 403, 404, 409, 422, 429, 500] {
            let mock = AuditHTTP([(status, Data())])
            do { _ = try await GitHubClient(token: "fake", transport: mock).test(); XCTFail("Expected HTTP error") }
            catch let error as HTTPFailure { XCTAssertEqual(error.status, status) }
            let requests = await mock.recorded(); XCTAssertEqual(requests.count, 1)
        }
    }
    func testLargeRepositoryRawFallbackDetectsInterveningChange() async throws {
        let first = Data(#"{"type":"file","sha":"first","encoding":"none","content":"","size":1048577}"#.utf8)
        let changed = Data(#"{"type":"file","sha":"changed","encoding":"none","content":"","size":1048577}"#.utf8)
        let mock = AuditHTTP([(200, first), (200, Data(String(repeating: "a", count: 1_048_577).utf8)), (200, changed)])
        do { _ = try await GitHubClient(token: "fake", transport: mock).readRepository(.init(kind: .repository, repository: "a/b", path: "x.txt", version: "")); XCTFail("Expected race detection") } catch { }
    }
}
