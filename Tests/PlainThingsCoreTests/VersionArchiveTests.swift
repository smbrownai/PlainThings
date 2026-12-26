import XCTest
import CryptoKit
@testable import PlainThingsCore

final class VersionArchiveTests: XCTestCase {
    private func fixture() throws -> (URL, VersionArchive) {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("PlainThingsVersions-\(UUID())")
        let archive = VersionArchive(root: base.appendingPathComponent("History.git"), libraryID: UUID(), libraryKey: .init(size: .bits256))
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        try archive.configure(.init(enabled: true)); return (base, archive)
    }
    func testGitInteroperabilityEncryptedObjectsAndContentReuse() throws {
        let (_, archive) = try fixture(), note = NoteBuffer(title: "PRIVATE TITLE Q7", text: "PRIVATE BODY 8F🦊\nsecond line", language: .swift)
        let first = try XCTUnwrap(archive.checkpoint(note, label: "PRIVATE LABEL A2", reason: .saved))
        let second = try XCTUnwrap(archive.checkpoint(note, label: "second", reason: .saved))
        XCTAssertEqual(first.contentObjectID, second.contentObjectID)
        XCTAssertEqual(try archive.versions(note.id).map(\.id), [second.id,first.id])
        XCTAssertEqual(try archive.content(first), VersionContent(note))
        for c in try archive.git.chain(note.id) {
            let (_, commit) = try archive.git.read(c.oid)
            XCTAssertNil(commit.range(of: Data(note.title.utf8)))
            for oid in try archive.git.entries(c.tree).values {
                let (_, blob) = try archive.git.read(oid)
                for secret in [note.text,note.title,"PRIVATE LABEL A2"] { XCTAssertNil(blob.range(of: Data(secret.utf8))) }
            }
        }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--git-dir=\(archive.git.root.path)","fsck","--full","--strict"]
        let output = Pipe(); process.standardOutput = output; process.standardError = output
        try process.run(); let bytes = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus,0,String(decoding: bytes,as:UTF8.self))
        // Git is used by this test only; production never launches it.
    }
    func testAutomaticThrottleDeduplicationAndExplicitNamedVersions() throws {
        let (_, a) = try fixture(); var note = NoteBuffer(text:"one");let start=Date()
        _ = try a.checkpoint(note,reason:.initial,now:start)
        XCTAssertNil(try a.checkpoint(note,reason:.automatic,now:start.addingTimeInterval(100)))
        note.text="two"
        XCTAssertNil(try a.checkpoint(note,reason:.automatic,now:start.addingTimeInterval(59)))
        XCTAssertNotNil(try a.checkpoint(note,reason:.automatic,now:start.addingTimeInterval(60)))
        let saved=try XCTUnwrap(a.checkpoint(note,label:"",reason:.saved,now:start.addingTimeInterval(61)))
        XCTAssertEqual(saved.label,"Saved version")
        XCTAssertEqual(try a.versions(note.id).count,3)
        try a.configure(.init(enabled:false));XCTAssertNil(try a.checkpoint(note,reason:.automatic))
        XCTAssertEqual(try a.versions(note.id).count,3)
    }
    func testRetentionKeepsNamedAndLatestAndPerBufferDeletionPrunesObjects() throws {
        let (_,a)=try fixture();var note=NoteBuffer(text:"old"),other=NoteBuffer(text:"other");let now=Date(),old=now.addingTimeInterval(-40*86400)
        let obsolete=try XCTUnwrap(a.checkpoint(note,reason:.automatic,now:old))
        note.text="named";let named=try XCTUnwrap(a.checkpoint(note,label:"keep",reason:.saved,now:old.addingTimeInterval(100)))
        note.text="recent";let latest=try XCTUnwrap(a.checkpoint(note,reason:.automatic,now:now))
        _ = try a.checkpoint(other,reason:.initial,now:old)
        try a.retain(now:now)
        XCTAssertEqual(try a.versions(note.id).map(\.id),[latest.id,named.id]);XCTAssertThrowsError(try a.git.read(obsolete.contentObjectID))
        XCTAssertEqual(try a.versions(other.id).count,1)
        try a.retain(now:now,removeVersion:named.id)
        XCTAssertEqual(try a.versions(note.id).map(\.id),[latest.id])
        try a.retain(now:now,removeBuffer:note.id)
        XCTAssertTrue(try a.versions(note.id).isEmpty);XCTAssertThrowsError(try a.git.read(named.contentObjectID))
        other.text="retained";_ = try a.checkpoint(other,label:"safe",reason:.saved)
        XCTAssertEqual(try a.versions(other.id).count,2)
    }
    func testWrongKeysTamperingAndCrossBufferIdentityFailClosed() throws {
        let (_,a)=try fixture();let note=NoteBuffer(text:"secret")
        let record=try XCTUnwrap(a.checkpoint(note,reason:.initial))
        let wrong=VersionArchive(root:a.git.root,libraryID:a.libraryID,libraryKey:.init(size:.bits256))
        XCTAssertThrowsError(try wrong.settings());XCTAssertThrowsError(try wrong.versions(note.id))
        let alternate=UUID();try a.git.advance(alternate,to:a.git.tip(note.id))
        XCTAssertThrowsError(try a.versions(alternate))
        try a.git.advance(alternate,to:nil)
        let path=try a.git.safe("objects/\(record.contentObjectID.prefix(2))/\(record.contentObjectID.dropFirst(2))")
        var bytes=try Data(contentsOf:path);bytes[bytes.count-1] ^= 1;try bytes.write(to:path)
        XCTAssertThrowsError(try a.content(record));XCTAssertThrowsError(try a.retain())
        XCTAssertEqual(try a.versions(note.id).count,1)
    }
    func testOrphansDoNotAdvanceReferencesAndExternalLayoutsArePreserved() throws {
        let (_,a)=try fixture();let note=NoteBuffer(text:"safe");_ = try a.checkpoint(note,reason:.initial)
        let orphan=try a.git.object("blob",Data("opaque abandoned object".utf8)),tip=try a.git.tip(note.id)
        XCTAssertEqual(try a.versions(note.id).count,1);try a.retain();XCTAssertThrowsError(try a.git.read(orphan));XCTAssertEqual(try a.git.tip(note.id),tip)
        try FileManager.default.createDirectory(at:a.git.safe("objects/pack"),withIntermediateDirectories:true)
        XCTAssertThrowsError(try a.versions(note.id));XCTAssertEqual(try a.git.tip(note.id),tip)
    }
    func testSymlinkCannotRedirectWritesOrArchiveDeletion() throws {
        let(base,a)=try fixture(),outside=base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at:outside,withIntermediateDirectories:true)
        try FileManager.default.createSymbolicLink(at:a.git.root.appendingPathComponent("objects/ab"),withDestinationURL:outside)
        XCTAssertThrowsError(try a.git.write(Data("test".utf8),path:"objects/ab/unsafe"))
        XCTAssertThrowsError(try a.removeAll());XCTAssertTrue(FileManager.default.fileExists(atPath:a.git.root.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath:outside.path).isEmpty)
    }
    func testProtectedStoreLockRecoveryHeaderUpgradeAndDecryptionGuard() async throws {
        let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("PlainThingsVersionStore-\(UUID())"),store=BufferStore(root:root)
        addTeardownBlock { await store.closeProtectedLibrary();try? FileManager.default.removeItem(at:root) }
        let key=SymmetricKey(size:.bits256),recovery=LibraryRecoveryKey(),id=UUID()
        var header=LibraryProtection(libraryID:id,recoveryWrappedKey:try recovery.wrap(key,libraryID:id));try header.authenticate(with:key)
        let note=NoteBuffer(title:"private",text:"recover me");try await store.save(note)
        do { try await store.configureVersionHistory(.init(enabled:true));XCTFail("Plaintext library allowed history") }catch{}
        try await store.enableEncryption(header,key:key);try await store.configureVersionHistory(.init(enabled:true))
        let loadedHeader = try await store.protectionStatus(); let current=try XCTUnwrap(loadedHeader);XCTAssertEqual(current.version,2)
        let backup=try JSONDecoder().decode(LibraryProtection.self,from:Data(contentsOf:root.appendingPathComponent("LibraryProtection.json.previous")));XCTAssertEqual(backup.version,2)
        let saved = try await store.checkpoint(note,reason:.initial); let record=try XCTUnwrap(saved)
        do{try await store.disableEncryption();XCTFail("Archive stranded")}catch{}
        await store.lock()
        do{_ = try await store.versions(note.id);XCTFail("Locked history readable")}catch{}
        try await store.unlock(key:try recovery.unwrap(current))
        let contents=try await store.versionContent(record);XCTAssertEqual(contents.text,note.text)
        try await store.configureVersionHistory(.init(enabled:false))
        do{try await store.disableEncryption();XCTFail("Paused archive stranded")}catch{}
        try await store.deleteAllVersions();try await store.disableEncryption()
        let plain=try await store.load();XCTAssertEqual(plain.buffers.first?.text,note.text)
    }
    func testDiffIsAccurateAndBounded() {
        XCTAssertEqual(VersionComparison.unified(old:"alpha\nbeta",new:"alpha\ngamma"),"  alpha\n− beta\n+ gamma")
        XCTAssertEqual(VersionComparison.unified(old:"🦊",new:"🦊"),"  🦊")
        XCTAssertNil(VersionComparison.unified(old:String(repeating:"x",count:300_000),new:""))
    }
    func testGistReadableLabelFallback() throws {
        func gist(_ description:String?,_ files:String) throws -> GistSummary {
            let json="{\"id\":\"internal-id\",\"public\":false,\"description\":\(description.map{"\"\($0)\""} ?? "null"),\"files\":\(files)}"
            return try JSONDecoder().decode(GistSummary.self,from:Data(json.utf8))
        }
        let files="{\"note.txt\":{\"filename\":\"note.txt\"}}"
        XCTAssertEqual(try gist("Readable description",files).displayName,"Readable description")
        XCTAssertEqual(try gist("   ",files).displayName,"note.txt")
        XCTAssertEqual(try gist(nil,"{}").displayName,"internal-id")
    }
}

extension VersionArchiveTests {
    func testTargetedRemovalDoesNotExpireOtherHistoryAndPreservesExactUTF8() throws {
        let (_, archive) = try fixture()
        let now = Date(), target = NoteBuffer(text: "target")
        var other = NoteBuffer(text: "é")
        let old = try XCTUnwrap(archive.checkpoint(other, reason:.automatic, now:now.addingTimeInterval(-100*86400)))
        other.text = "e\u{301}"
        let new = try XCTUnwrap(archive.checkpoint(other, reason:.automatic, now:now))
        XCTAssertNotEqual(old.contentObjectID, new.contentObjectID)
        let remove = try XCTUnwrap(archive.checkpoint(target, reason:.saved))
        try archive.retain(removeVersion:remove.id)
        XCTAssertEqual(try archive.versions(other.id).map(\.id), [new.id, old.id])
    }
}

extension VersionArchiveTests {
    func testMissingContentBlocksPruningBeforeRefChanges() throws {
        let (_, a) = try fixture()
        let first = NoteBuffer(text:"one"), second = NoteBuffer(text:"two")
        let target = try XCTUnwrap(a.checkpoint(first,reason:.saved))
        let missing = try XCTUnwrap(a.checkpoint(second,reason:.saved)).contentObjectID
        let tip = try a.git.tip(first.id)
        try FileManager.default.removeItem(at:a.git.safe("objects/\(missing.prefix(2))/\(missing.dropFirst(2))"))
        XCTAssertThrowsError(try a.retain(removeVersion:target.id))
        XCTAssertEqual(try a.git.tip(first.id),tip)
    }
    func testHistoryScaling() throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_PERFORMANCE"] == "1" else { throw XCTSkip("Opt-in scaling benchmark") }
        let (_, a) = try fixture(), note = NoteBuffer(text:"shared content")
        for count in 1...1000 {
            _ = try a.checkpoint(note,reason:.saved)
            if [1,100,1000].contains(count) {
                let start = Date()
                for _ in 0..<20 { XCTAssertNil(try a.checkpoint(note,reason:.automatic,now:Date().addingTimeInterval(120))) }
                print("History benchmark versions=\(count) mean_ms=\(Date().timeIntervalSince(start)*50)")
                XCTAssertEqual(try a.catalog().count,1)
            }
        }
        XCTAssertEqual(try a.versions(note.id).count,1000)
    }
}
