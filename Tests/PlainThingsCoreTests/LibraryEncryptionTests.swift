import XCTest
import CryptoKit
@testable import PlainThingsCore

private final class ConversionFault: @unchecked Sendable {
    private let lock = NSLock()
    private var limit: Int?
    private var count = 0
    func set(_ limit: Int?) { lock.withLock { self.limit = limit; count = 0 } }
    func check(_ stage: BufferWriteStage) throws {
        guard stage == .currentCopy else { return }
        try lock.withLock { count += 1; if let limit, count > limit { throw PlainError("Injected conversion/write interruption") } }
    }
}
final class LibraryEncryptionTests: XCTestCase {
    private func fixture(fault: ConversionFault? = nil) throws -> (URL, BufferStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsCipher-\(UUID())")
        let store = BufferStore(root: root, failureInjector: { stage, _ in try fault?.check(stage) })
        addTeardownBlock { await store.closeProtectedLibrary(); try? FileManager.default.removeItem(at: root) }
        return (root, store)
    }
    private func settings(key: SymmetricKey, recovery: LibraryRecoveryKey = LibraryRecoveryKey()) throws -> LibraryProtection {
        let id = UUID(); var result = LibraryProtection(libraryID: id, recoveryWrappedKey: try recovery.wrap(key, libraryID: id))
        try result.authenticate(with: key); return result
    }
    func testLocalStorageBreakdown() async throws {
        let (root, store) = try fixture()
        _ = try await store.load()
        let empty = try await LibraryStorageUsage.measure(at: root)
        XCTAssertEqual(empty.total, 0)
        let manager = FileManager.default
        func write(_ path: String, blocks: Int) throws -> Int {
            let url = root.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 42, count: blocks * 16384).write(to: url)
            return try XCTUnwrap(url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize)
        }
        let current = try write("Buffers/a.json", blocks: 1)
        let previous = try write("Buffers/a.json.previous", blocks: 2)
        let recovery = try write("Recovery/b.json", blocks: 3)
        let versions = try write("VersionHistory.git/objects/ab/cd", blocks: 4)
        let deleted = try write("Recently Deleted/c.json", blocks: 5)
        let metadata = try write(".metadata", blocks: 6)
        try manager.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root)
        try manager.linkItem(at: root.appendingPathComponent("Buffers/a.json"),
                             to: root.appendingPathComponent("Buffers/copy.json"))
        let usage = try await LibraryStorageUsage.measure(at: root)
        XCTAssertEqual(usage.buffers, current)
        XCTAssertEqual(usage.versions, versions)
        XCTAssertEqual(usage.recovery, previous + recovery)
        XCTAssertEqual(usage.deleted, deleted)
        XCTAssertEqual(usage.other, metadata)
        XCTAssertEqual(usage.total, current + previous + recovery + versions + deleted + metadata)
    }
    func testPlainLibraryInspectionWhileAtomicSavesContinue() async throws {
        let (root, store) = try fixture()
        let note = NoteBuffer(title: "Synthetic concurrent inspection", text: String(repeating: "text", count: 10000))
        try await store.save(note)
        let original = note
        let writer = Task {
            var changed = original
            for _ in 0..<100 { changed.text += "x"; changed.touch(content: true); try await store.save(changed) }
        }
        for _ in 0..<100 {
            let inspection = BufferStore(root: root)
            do { _ = try await inspection.protectionStatus() }
            catch { XCTFail("Concurrent plaintext inspection: \(error)"); break }
        }
        try await writer.value
    }
    func testCipherFreshNoncesAndRejectsWrongKeyTamperPathAndLibrary() throws {
        let key = SymmetricKey(size: .bits256), id = UUID(), plain = Data("synthetic confidential text".utf8)
        let a = try LibraryCipher.seal(plain, key: key, libraryID: id, path: "Buffers/fixture.json")
        let b = try LibraryCipher.seal(plain, key: key, libraryID: id, path: "Buffers/fixture.json")
        XCTAssertNotEqual(a,b); XCTAssertFalse(a.range(of: plain) != nil)
        XCTAssertEqual(try LibraryCipher.open(a, key: key, libraryID: id, path: "Buffers/fixture.json"), plain)
        XCTAssertThrowsError(try LibraryCipher.open(a, key: SymmetricKey(size: .bits256), libraryID: id, path: "Buffers/fixture.json"))
        XCTAssertThrowsError(try LibraryCipher.open(a, key: key, libraryID: UUID(), path: "Buffers/fixture.json"))
        XCTAssertThrowsError(try LibraryCipher.open(a, key: key, libraryID: id, path: "Buffers/another.json"))
        var changed = a; changed[changed.count - 1] ^= 1
        XCTAssertThrowsError(try LibraryCipher.open(changed, key: key, libraryID: id, path: "Buffers/fixture.json"))
        XCTAssertThrowsError(try LibraryCipher.open(plain, key: key, libraryID: id, path: "Buffers/fixture.json"))
    }
    func testRecoveryFormattingChecksumWrongKeyAndHeaderTampering() throws {
        let key = SymmetricKey(size: .bits256), recovery = LibraryRecoveryKey(), header = try settings(key: key, recovery: recovery)
        let parsed = try LibraryRecoveryKey(text: recovery.text.lowercased())
        XCTAssertTrue(try parsed.unwrap(header).withUnsafeBytes { Data($0) } == key.withUnsafeBytes { Data($0) })
        XCTAssertThrowsError(try LibraryRecoveryKey(text: "PT1-incomplete"))
        XCTAssertThrowsError(try LibraryRecoveryKey(text: String(recovery.text.dropLast()) + "Z"))
        XCTAssertThrowsError(try LibraryRecoveryKey().unwrap(header))
        var changed = header; changed.requiresAuthentication = true
        XCTAssertThrowsError(try changed.validate(with: key)); XCTAssertThrowsError(try recovery.unwrap(changed))
        changed = header; changed.keyID = UUID(); XCTAssertThrowsError(try changed.validate(with: key))
    }
    func testEncryptsLivePreviousDeletedAndOpaqueRecoveryAndPreservesEverythingOnDisable() async throws {
        let (root,store) = try fixture(); var note = NoteBuffer(title:"PRIVATE TITLE",text:"PRIVATE TEXT")
        note.messages = [ChatMessage(role:"user",text:"PRIVATE HISTORY",provider:.openAI,model:"fixture")]
        try await store.save(note); note.text += " changed"; note.touch(content:true); try await store.save(note)
        let removed = NoteBuffer(title:"PRIVATE TRASH",text:"PRIVATE DELETED TEXT"); _ = try await store.delete(removed)
        let opaque = Data([0xff,0,0xfe]) + Data("PRIVATE DAMAGED EVIDENCE".utf8)
        let evidence = root.appendingPathComponent("Recovery/\(note.id.uuidString)-fixture.damaged"); try opaque.write(to:evidence)
        let key = SymmetricKey(size:.bits256), header = try settings(key:key)
        try await store.enableEncryption(header,key:key)
        for directory in ["Buffers","Recently Deleted","Recovery"] {
            for file in try FileManager.default.contentsOfDirectory(at:root.appendingPathComponent(directory),includingPropertiesForKeys:nil) {
                let bytes=try Data(contentsOf:file);XCTAssertTrue(LibraryCipher.isEncrypted(bytes));XCTAssertNil(bytes.range(of:Data("PRIVATE".utf8)))
            }
        }
        XCTAssertTrue(try LibraryCipher.open(Data(contentsOf:evidence),key:key,libraryID:header.libraryID,path:"Recovery/\(evidence.lastPathComponent)") == opaque)
        let loaded=try await store.load();XCTAssertEqual(loaded.buffers.first?.text,note.text);XCTAssertEqual(loaded.buffers.first?.messages.count,1)
        let trash=try await store.deleted();XCTAssertEqual(trash.first?.id,removed.id)
        await store.lock()
        do { _=try await store.load();XCTFail("Locked read allowed") } catch {}
        do { try await store.save(note);XCTFail("Locked write allowed") } catch {}
        try await store.unlock(key:key);try await store.disableEncryption()
        let status=try await store.protectionStatus();XCTAssertNil(status)
        XCTAssertTrue(try Data(contentsOf:evidence)==opaque)
        let plain=try Data(contentsOf:root.appendingPathComponent("Buffers/\(note.id.uuidString).json"));XCTAssertFalse(LibraryCipher.isEncrypted(plain));XCTAssertNotNil(plain.range(of:Data("PRIVATE TEXT".utf8)))
    }
    func testEncryptedDeleteRestoreAndClearHistoryRetainedCopies() async throws {
        let (root,store)=try fixture();var note=NoteBuffer(text:"keep source");note.messages=[ChatMessage(role:"user",text:"HISTORY TO REMOVE",provider:.claude,model:"fixture")]
        try await store.save(note);let key=SymmetricKey(size:.bits256),header=try settings(key:key);try await store.enableEncryption(header,key:key)
        _=try await store.delete(note);let deleted=try await store.deleted();XCTAssertEqual(deleted.count,1)
        let restored=try await store.restore(deleted[0]);note=restored.buffer;note.messages=[];note.touch();try await store.clearHistory(note)
        let current=try await store.load();XCTAssertTrue(current.buffers[0].messages.isEmpty)
        let path="Buffers/\(note.id.uuidString).json.previous"
        let raw=try Data(contentsOf:root.appendingPathComponent(path)),decoded=try LibraryCipher.open(raw,key:key,libraryID:header.libraryID,path:path)
        XCTAssertTrue(try JSONDecoder().decode(NoteBuffer.self,from:decoded).messages.isEmpty)
        _=try await store.delete(note);let trash=try await store.deleted();try await store.permanentlyDelete(trash[0]);let final=try await store.deleted();XCTAssertTrue(final.isEmpty)
    }
    func testCorruptCipherUsesProtectedPreviousAndReencryptsDamagedEvidenceForItsNewPath() async throws {
        let (root,store)=try fixture();var note=NoteBuffer(text:"previous");try await store.save(note)
        let key=SymmetricKey(size:.bits256),header=try settings(key:key);try await store.enableEncryption(header,key:key)
        note.text="latest";note.touch(content:true);try await store.save(note)
        let path=root.appendingPathComponent("Buffers/\(note.id.uuidString).json");var data=try Data(contentsOf:path);data[data.count-1]^=1;try data.write(to:path)
        let recovered=try await store.load();XCTAssertEqual(recovered.buffers.first?.text,"previous");XCTAssertEqual(recovered.notices.count,1)
        let files=try FileManager.default.contentsOfDirectory(at:root.appendingPathComponent("Recovery"),includingPropertiesForKeys:nil)
        XCTAssertEqual(files.count,1)
        let preserved=try LibraryCipher.open(Data(contentsOf:files[0]),key:key,libraryID:header.libraryID,path:"Recovery/\(files[0].lastPathComponent)")
        XCTAssertTrue(preserved==data)
        await store.lock();try await store.unlock(key:key) // opaque evidence must also authenticate at its new path
    }
    func testInterruptedEncryptionResumesWithoutPlaintextFallback() async throws {
        let fault=ConversionFault(),(root,store)=try fixture(fault:fault)
        for i in 0..<3 { try await store.save(NoteBuffer(title:"Note \(i)",text:"private value \(i)")) }
        let key=SymmetricKey(size:.bits256),header=try settings(key:key);fault.set(1)
        do { try await store.enableEncryption(header,key:key);XCTFail("Expected interruption") } catch {}
        let pending=try await store.protectionStatus();XCTAssertEqual(pending?.mode,.encrypting)
        do { _=try await store.load();XCTFail("Mixed state read allowed") } catch {}
        await store.closeProtectedLibrary();fault.set(nil)
        let reopened=BufferStore(root:root);try await reopened.unlock(key:key);let result=try await reopened.load();XCTAssertEqual(result.buffers.count,3)
        let status=try await reopened.protectionStatus();XCTAssertEqual(status?.mode,.encrypted)
        await reopened.closeProtectedLibrary()
    }
    func testInterruptedDecryptionResumesToOriginalPlainFormat() async throws {
        let fault=ConversionFault(),(root,store)=try fixture(fault:fault)
        for i in 0..<3 {try await store.save(NoteBuffer(text:"original \(i)"))}
        let key=SymmetricKey(size:.bits256);try await store.enableEncryption(settings(key:key),key:key);fault.set(1)
        do {try await store.disableEncryption();XCTFail("Expected interruption")}catch{}
        let pending=try await store.protectionStatus();XCTAssertEqual(pending?.mode,.decrypting)
        await store.closeProtectedLibrary();let reopened=BufferStore(root:root);try await reopened.unlock(key:key)
        let status=try await reopened.protectionStatus();XCTAssertNil(status)
        let result=try await reopened.load();XCTAssertEqual(result.buffers.count,3);await reopened.closeProtectedLibrary()
    }
    func testInterruptedMigrationRejectsChangedFileAndPreservesIt() async throws {
        let fault=ConversionFault(),(root,store)=try fixture(fault:fault)
        let note=NoteBuffer(text:"original");try await store.save(note)
        let key=SymmetricKey(size:.bits256);fault.set(0)
        do {try await store.enableEncryption(settings(key:key),key:key);XCTFail("Expected interruption")}catch{}
        let path=root.appendingPathComponent("Buffers/\(note.id.uuidString).json"),changed=Data("externally changed".utf8);try changed.write(to:path)
        await store.lock();fault.set(nil)
        do {try await store.unlock(key:key);XCTFail("Changed source accepted")}catch{}
        XCTAssertTrue(try Data(contentsOf:path)==changed)
    }
    func testMissingCorruptHeaderAndRecoveryFromAuthenticatedBackup() async throws {
        let (root,store)=try fixture();let note=NoteBuffer(title:"Original",text:"protected source");try await store.save(note)
        let key=SymmetricKey(size:.bits256),recovery=LibraryRecoveryKey();try await store.enableEncryption(settings(key:key,recovery:recovery),key:key)
        var updated=note;updated.text="updated after conversion";updated.touch(content:true);try await store.save(updated)
        await store.closeProtectedLibrary()
        let header=root.appendingPathComponent("LibraryProtection.json");try Data("damaged".utf8).write(to:header)
        let reopened=BufferStore(root:root)
        do {_=try await reopened.load();XCTFail("Corrupt header allowed fallback")}catch{}
        var backup=try await reopened.recoveryProtection();let restored=try recovery.unwrap(backup)
        backup.keyID=UUID();try backup.authenticate(with:restored);try await reopened.replaceProtection(backup,key:restored,recovering:true)
        let loaded=try await reopened.load();XCTAssertEqual(loaded.buffers.first?.text,updated.text)
        await reopened.closeProtectedLibrary();try FileManager.default.removeItem(at:header)
        let missing=BufferStore(root:root)
        do {_=try await missing.load();XCTFail("Missing header allowed fallback")}catch{}
        await missing.closeProtectedLibrary()
    }
    func testRecoveryRejectsUnexpectedPlaintextAndChangedInterruptedJournal() async throws {
        let fault=ConversionFault(),(root,store)=try fixture(fault:fault)
        let note=NoteBuffer(text:"original authenticated source");try await store.save(note)
        let key=SymmetricKey(size:.bits256),recovery=LibraryRecoveryKey(),settings=try settings(key:key,recovery:recovery)
        fault.set(0)
        do{try await store.enableEncryption(settings,key:key);XCTFail("Expected interruption")}catch{}
        let path=root.appendingPathComponent("Buffers/\(note.id.uuidString).json"),original=try Data(contentsOf:path)
        let changed=Data("changed plaintext".utf8);try changed.write(to:path);fault.set(nil)
        let pendingValue=try await store.protectionStatus();let pending=try XCTUnwrap(pendingValue)
        do{try await store.replaceProtection(pending,key:key,recovering:true);XCTFail("Recovery bypassed interrupted journal")}catch{}
        XCTAssertTrue(try Data(contentsOf:path)==changed)
        try original.write(to:path);try await store.unlock(key:key)
        let completeValue=try await store.protectionStatus();let complete=try XCTUnwrap(completeValue),cipher=try Data(contentsOf:path)
        try changed.write(to:path)
        do{try await store.replaceProtection(complete,key:key,recovering:true);XCTFail("Recovery accepted unexpected plaintext")}catch{}
        XCTAssertTrue(try Data(contentsOf:path)==changed);try cipher.write(to:path)
    }
    func testProtectedLibraryRejectsConcurrentInstanceAndWrongUnlockKey() async throws {
        let (root,store)=try fixture();try await store.save(NoteBuffer(text:"secret"));let key=SymmetricKey(size:.bits256)
        try await store.enableEncryption(settings(key:key),key:key);await store.lock()
        let other=BufferStore(root:root)
        do {_=try await other.protectionStatus();XCTFail("Concurrent lease allowed")}catch{}
        await store.closeProtectedLibrary()
        do {try await other.unlock(key:SymmetricKey(size:.bits256));XCTFail("Wrong key allowed")}catch{}
        try await other.unlock(key:key);let result=try await other.load();XCTAssertEqual(result.buffers.count,1);await other.closeProtectedLibrary()
    }
    func testEncryptedSessionSnapshotOnlyOpensWithUnlockedLibraryKey() async throws {
        let (_,store)=try fixture();let key=SymmetricKey(size:.bits256);try await store.enableEncryption(settings(key:key),key:key)
        let source=Data("unsaved private snapshot".utf8),sealed=try await store.sealSession(source)
        XCTAssertNil(sealed.range(of:source));await store.lock()
        do {_=try await store.openSession(sealed);XCTFail("Locked snapshot allowed")}catch{}
        try await store.unlock(key:key);let result=try await store.openSession(sealed);XCTAssertTrue(result==source)
    }
    func testSymlinkRejectedBeforeConversionAndExternalFilePreserved() async throws {
        let (root,store)=try fixture();try await store.save(NoteBuffer(text:"regular"))
        let external=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsOutside-\(UUID())");let contents=Data("outside unchanged".utf8);try contents.write(to:external)
        defer{try? FileManager.default.removeItem(at:external)}
        try FileManager.default.createSymbolicLink(at:root.appendingPathComponent("Buffers/link.json"),withDestinationURL:external)
        let key=SymmetricKey(size:.bits256)
        do {try await store.enableEncryption(settings(key:key),key:key);XCTFail("Symlink accepted")}catch{}
        XCTAssertTrue(try Data(contentsOf:external)==contents);XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("LibraryProtection.json").path))
    }
    func testRecoveryExportUsesPrivatePermissionsAndRejectsLibraryDestination() throws {
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsRecoveryExport-\(UUID())")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer{try? FileManager.default.removeItem(at:directory)}
        let library=directory.appendingPathComponent("Library"),destination=directory.appendingPathComponent("recovery.txt")
        try RecoveryKeyExport.write("synthetic secret",to:destination,libraryRoot:library)
        let attributes=try FileManager.default.attributesOfItem(atPath:destination.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue,0o600)
        XCTAssertThrowsError(try RecoveryKeyExport.write("secret",to:library.appendingPathComponent("key.txt"),libraryRoot:library))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:directory.path),["recovery.txt"])
    }

}
