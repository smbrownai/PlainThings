import XCTest
@testable import PlainThingsCore

final class DocumentImportTests:XCTestCase {
    static var fixtures:URL{URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/WordImport")}
    func testActualZIPFixturesExtractBodyUnicodeParagraphsTablesAndPlainTextOnly()throws {
        let expected=try String(contentsOf:Self.fixtures.appendingPathComponent("expected.txt"),encoding:.utf8)
        for file in ["body.docx","stored.docx","strict.docx"] {
            let url=Self.fixtures.appendingPathComponent(file),before=try Data(contentsOf:url),result=try DocumentImport.read(url)
            XCTAssertEqual(result.text,expected,file);XCTAssertEqual(result.language,.plainText)
            XCTAssertEqual(result.title,url.deletingPathExtension().lastPathComponent)
            XCTAssertEqual(try Data(contentsOf:url),before)
            for secret in ["deleted secret","hidden secret","drawing secret","SECRET_INSTRUCTION","HEADER_SECRET","COMMENT_SECRET"]{XCTAssertFalse(result.text.contains(secret))}
        }
    }
    func testMalformedMacroEntityAndPasswordContainersFailWithoutPartialText()throws {
        for file in ["macro.docx","malformed.docx","entity.docx","utf16-entity.docx"]{XCTAssertThrowsError(try DocumentImport.read(Self.fixtures.appendingPathComponent(file)),file)}
        XCTAssertThrowsError(try DocumentImport.wordText(Data([0xd0,0xcf,0x11,0xe0])))
        XCTAssertThrowsError(try DocumentImport.wordText(Data(repeating:0,count:DocumentImport.maximumWordBytes+1)))
    }
    func testCRCAndOversizedDeclaredXMLAreRejected()throws {
        let original=try Data(contentsOf:Self.fixtures.appendingPathComponent("stored.docx"))
        var damaged=original;let marker=try XCTUnwrap(damaged.range(of:Data("Hello".utf8)));damaged[marker.lowerBound] ^= 1
        XCTAssertThrowsError(try DocumentImport.wordText(damaged))
        // Patch the independent fixture's central expanded size for main document XML.
        var large=original,offset=0
        while offset+46<large.count {
            if Array(large[offset..<(offset+4)]) == [0x50,0x4b,0x01,0x02] {
                let n=Int(large[offset+28])|Int(large[offset+29])<<8
                if offset+46+n<=large.count,String(data:large[(offset+46)..<(offset+46+n)],encoding:.utf8)=="word/document.xml" {
                    for i in 0..<4{large[offset+24+i]=0xff};break
                }
            };offset+=1
        }
        XCTAssertThrowsError(try DocumentImport.wordText(large))
    }
    func testTextReadsPreserveSupportedLanguagesAndRejectNonlocalOrDirectories()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsImportRead-\(UUID())")
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:root)}
        for ext in ["txt","md","json","py","sh","swift"] {
            let url=root.appendingPathComponent("Unicode.\(ext)");try Data("é🌍\ntext".utf8).write(to:url)
            let result=try DocumentImport.read(url);XCTAssertEqual(result.text,"é🌍\ntext");XCTAssertEqual(result.language,.fromExtension(ext))
        }
        XCTAssertThrowsError(try DocumentImport.read(root));XCTAssertThrowsError(try DocumentImport.read(URL(string:"https://example.com/document.docx")!))
        XCTAssertTrue(DocumentImport.supportsDrop(root.appendingPathComponent("x.DOCX")))
        XCTAssertFalse(DocumentImport.supportsDrop(root.appendingPathComponent("x.png")))
        XCTAssertFalse(DocumentImport.supportsDrop(URL(string:"https://example.com/x.txt")!))
    }
}
