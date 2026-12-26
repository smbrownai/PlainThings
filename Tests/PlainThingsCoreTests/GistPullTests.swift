import XCTest
import CryptoKit
@testable import PlainThingsCore

final class GistPullTests: XCTestCase {
    private func source(_ text: String = "base") -> NoteBuffer {
        var note = NoteBuffer(title:"Local title",text:text,language:.markdown)
        note.remote = .init(kind:.gist,path:"note.md",gistID:"abc123",version:GitHubClient.digest("base"))
        note.messages = [ChatMessage(role:"user",text:"keep history",provider:.apple,model:"local")]
        return note
    }
    private func remote(_ text: String = "remote") -> RemoteText { .init(text:text,binding:.init(kind:.gist,path:"note.md",gistID:"abc123",version:GitHubClient.digest(text))) }
    func testClassificationPreservesLocalEditsAndRecognizesRevertedOrMatchingText() throws {
        let cases:[(String,String,GistPullDisposition)] = [("base","remote",.ready),("local","remote",.conflict),("local","base",.unchanged),("base","base",.unchanged),("remote","remote",.matching)]
        for (local,upstream,state) in cases { XCTAssertEqual(try GistPullReview(source:source(local),remote:remote(upstream)).disposition,state) }
        var reverted=source();reverted.contentRevision=20
        XCTAssertTrue(try GistPullReview(source:reverted,remote:remote()).canApply)
        XCTAssertThrowsError(try GistPullReview(source:source("local"),remote:remote()).updatedBuffer())
    }
    func testUpdatedDocumentRetainsMetadataAndAdvancesBaselineTogether() throws {
        let old=source(),updated=try GistPullReview(source:old,remote:remote()).updatedBuffer()
        XCTAssertEqual(updated.id,old.id);XCTAssertEqual(updated.title,old.title);XCTAssertEqual(updated.language,old.language)
        XCTAssertEqual(updated.messages,old.messages);XCTAssertEqual(updated.created,old.created)
        XCTAssertEqual(updated.text,"remote");XCTAssertEqual(updated.remote?.version,GitHubClient.digest("remote"))
        XCTAssertEqual(updated.contentRevision,old.contentRevision+1);XCTAssertEqual(updated.remote?.localContentRevision,updated.contentRevision)
        let matched=source("remote"),reconciled=try GistPullReview(source:matched,remote:remote()).updatedBuffer()
        XCTAssertEqual(reconciled.contentRevision,matched.contentRevision);XCTAssertEqual(reconciled.revision,matched.revision+1)
    }
    func testWrongDestinationUnknownBaselineAndForgedRemoteDigestAreRejected() throws {
        var note=source();note.remote?.version=""
        XCTAssertThrowsError(try GistPullReview(source:note,remote:remote()))
        note=source();note.remote?.gistID="another"
        XCTAssertThrowsError(try GistPullReview(source:note,remote:remote()))
        note=source();note.remote?.path="other.md"
        XCTAssertThrowsError(try GistPullReview(source:note,remote:remote()))
        var upstream=remote();upstream.binding.version=GitHubClient.digest("different")
        XCTAssertThrowsError(try GistPullReview(source:source(),remote:upstream))
    }
    func testStoreSavesNamedSafetyVersionBeforeAtomicTextAndBaselineCommit() async throws {
        let(root,store)=try await fixture();let note=source();try await store.save(note)
        let review=try GistPullReview(source:note,remote:remote())
        let updated=try await store.applyGistPull(review),load=try await store.load(),versions=try await store.versions(note.id)
        XCTAssertEqual(load.buffers.first,updated)
        let safety=try XCTUnwrap(versions.first);XCTAssertEqual(safety.label,"Before Gist Pull");XCTAssertTrue(safety.isNamed)
        let contents=try await store.versionContent(safety);XCTAssertEqual(contents.text,"base")
        let disk=try Data(contentsOf:root.appendingPathComponent("Buffers/\(note.id.uuidString).json"))
        XCTAssertTrue(LibraryCipher.isEncrypted(disk));XCTAssertNil(disk.range(of:Data("remote".utf8)))
        do{_ = try await store.applyGistPull(review);XCTFail("Stale source accepted")}catch{}
    }
    func testDisabledOrDamagedHistoryNeverReplacesBuffer() async throws {
        for damage in [false,true] {
            let(root,store)=try await fixture();let note=source();try await store.save(note)
            if damage { try Data("damaged".utf8).write(to:root.appendingPathComponent("VersionHistory.git/settings.enc")) }
            else { try await store.configureVersionHistory(.init(enabled:false)) }
            do{_ = try await store.applyGistPull(GistPullReview(source:note,remote:remote()));XCTFail("Missing safety version allowed")}catch{}
            let load=try await store.load();XCTAssertEqual(load.buffers.first,note)
        }
    }
    private func fixture() async throws -> (URL,BufferStore) {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsPullCore-\(UUID())"),store=BufferStore(root:root)
        addTeardownBlock { await store.closeProtectedLibrary();try? FileManager.default.removeItem(at:root) }
        let key=SymmetricKey(size:.bits256),recovery=LibraryRecoveryKey(),id=UUID()
        var header=LibraryProtection(libraryID:id,recoveryWrappedKey:try recovery.wrap(key,libraryID:id));try header.authenticate(with:key)
        try await store.enableEncryption(header,key:key);try await store.configureVersionHistory(.init(enabled:true))
        return(root,store)
    }
}
