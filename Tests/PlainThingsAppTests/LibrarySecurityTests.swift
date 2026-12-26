import XCTest
import AppKit
import SwiftUI
import CryptoKit
@testable import PlainThingsCore
@testable import PlainThings

@MainActor private final class FixtureLibraryKeys: LibraryKeyProvider {
    var authenticationAvailable = true
    var allowed = true
    var delay = false
    var delayReads = false
    var reading = false
    var authenticatedReads = 0
    var cancelled = 0
    var entries: [String: SymmetricKey] = [:]
    func authenticate(reason: String) async throws {
        authenticatedReads += 1
        if delay { try? await Task.sleep(for: .milliseconds(70)) }
        guard allowed else { throw PlainError("Fixture authentication cancelled") }
    }
    func prepare(key: SymmetricKey, protection: LibraryProtection, requireAuthentication: Bool) async throws -> LibraryProtection {
        if requireAuthentication { try await authenticate(reason:"fixture policy") }
        var value = protection; value.keyID = UUID(); value.requiresAuthentication = requireAuthentication
        value.keyWrappingPublicKey = requireAuthentication ? Data("fixture public protector".utf8) : nil
        value.wrappedLibraryKey = requireAuthentication ? Data("fixture wrapped key".utf8) : nil
        try value.authenticate(with:key);entries[value.keychainAccount]=key;return value
    }
    func read(_ protection: LibraryProtection) async throws -> SymmetricKey {
        if delayReads { reading = true; try? await Task.sleep(for: .milliseconds(70)) }
        if protection.requiresAuthentication { try await authenticate(reason:"fixture unlock") }
        guard let key=entries[protection.keychainAccount] else{throw PlainError("Fixture local key missing")}
        try protection.validate(with:key);return key
    }
    var failRemoval = false
    var removalFailure = "Injected deletion failure"
    func remove(_ protection: LibraryProtection) throws { if failRemoval { throw PlainError(removalFailure) }; entries[protection.keychainAccount]=nil }
    func cancel(){cancelled+=1}
}
private final class LibraryWriteFault: @unchecked Sendable {
    private let lock=NSLock();private var failing=false
    func set(_ value:Bool){lock.withLock{failing=value}}
    func check(_ stage:BufferWriteStage)throws{if stage == .currentCopy && lock.withLock({failing}){throw PlainError("Injected save failure")}}
}
@MainActor final class LibrarySecurityTests:XCTestCase {
    private func fixture(fault:LibraryWriteFault?=nil) async throws -> (AppModel,FixtureLibraryKeys,URL,UserDefaults){
        _=NSApplication.shared
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsSecurity-\(UUID())")
        let suite="PlainThingsSecurity.\(UUID())",defaults=UserDefaults(suiteName:suite)!,keys=FixtureLibraryKeys()
        let store=BufferStore(root:root,failureInjector:{stage,_ in try fault?.check(stage)})
        let model=AppModel(root:root,defaults:defaults,store:store,libraryKeys:keys);await model.load();_ = await model.flush()
        addTeardownBlock{await store.closeProtectedLibrary();try? FileManager.default.removeItem(at:root);UserDefaults(suiteName:suite)?.removePersistentDomain(forName:suite)}
        return(model,keys,root,defaults)
    }
    private func enable(_ model:AppModel)async throws->String{
        await model.prepareEncryption();let setup=try XCTUnwrap(model.encryptionSetup);let text=setup.recoveryText
        await model.enableEncryption();XCTAssertNotNil(model.protection);XCTAssertFalse(model.isLocked);return text
    }
    func testSetupCancelHasNoConversionAndNoOrphanKey()async throws{
        let(model,keys,root,_)=try await fixture();await model.prepareEncryption();XCTAssertNotNil(model.encryptionSetup);XCTAssertEqual(keys.entries.count,1)
        let canQuit=await model.flushForTermination();XCTAssertTrue(canQuit);XCTAssertNil(model.encryptionSetup);XCTAssertTrue(keys.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("LibraryProtection.json").path));_ = await model.flush()
    }
    func testStartupCancelledAuthenticationNoScratchAndNoFileMutation()async throws{
        let(model,keys,root,defaults)=try await fixture();let id=try XCTUnwrap(model.selectedID)
        model.textChanged(id,text:"private original source");_ = try await enable(model);await model.changeAuthentication(true)
        await model.lockBuffers();await model.store.closeProtectedLibrary();keys.allowed=false
        let before=try Data(contentsOf:root.appendingPathComponent("Buffers/\(id.uuidString).json"))
        let reopened=AppModel(root:root,defaults:defaults,libraryKeys:keys);await reopened.load()
        XCTAssertTrue(reopened.isLocked);XCTAssertTrue(reopened.buffers.isEmpty);XCTAssertNil(reopened.current)
        reopened.create(title:"must not appear");reopened.importRemote(RemoteText(text:"not imported",binding:.init(kind:.gist,path:"test",gistID:"test",version:"test")))
        XCTAssertTrue(reopened.buffers.isEmpty);XCTAssertTrue(try Data(contentsOf:root.appendingPathComponent("Buffers/\(id.uuidString).json"))==before)
        keys.allowed=true;await reopened.unlockLibrary();XCTAssertFalse(reopened.isLocked);XCTAssertEqual(reopened.current?.text,"private original source");XCTAssertEqual(reopened.buffers.count,1)
        _ = await reopened.flush();await reopened.store.closeProtectedLibrary()
    }
    func testLockScrubsNativeTextFindUndoDraftAndRestoresNavigation()async throws{
        let(model,_,_,_)=try await fixture();let first=try XCTUnwrap(model.selectedID);model.textChanged(first,text:"secret buffer source")
        model.create(title:"Second",text:"second content");let second=try XCTUnwrap(model.selectedID);model.select(first);_ = try await enable(model)
        let container=NSView(frame:.init(x:0,y:0,width:600,height:400)),coordinator=NativeEditor.Coordinator(model:model)
        coordinator.render(try XCTUnwrap(model.current),in:container);let view=try XCTUnwrap(model.editorSessions.scrollViews[first]?.documentView as? PlainTextView)
        view.insertText("new ",replacementRange:.init(location:0,length:0));model.aiPrompt="private unsent draft"
        await model.lockBuffers();XCTAssertTrue(model.isLocked);XCTAssertTrue(model.buffers.isEmpty);XCTAssertTrue(model.editorSessions.scrollViews.isEmpty)
        XCTAssertEqual(view.string,"");XCTAssertFalse(view.undoManager?.canUndo ?? true);XCTAssertEqual(model.aiPrompt,"")
        let retained = await model.store.hasActiveKey; XCTAssertFalse(retained, "Library key retained")
        await model.unlockLibrary();XCTAssertFalse(model.isLocked);XCTAssertEqual(model.selectedID,first);XCTAssertEqual(model.pinnedIDs,[first,second]);XCTAssertEqual(model.current?.text,"new secret buffer source")
        XCTAssertTrue(model.editorSessions.scrollViews.isEmpty);_ = await model.flush()
    }
    func testAuthenticationOffNeverPromptsAtStartupManualUnlockOrDecryption()async throws{
        let(model,keys,root,defaults)=try await fixture();_ = try await enable(model)
        await model.lockBuffers();let before=keys.authenticatedReads;await model.unlockLibrary();XCTAssertEqual(keys.authenticatedReads,before)
        await model.lockBuffers();await model.store.closeProtectedLibrary()
        let reads=keys.authenticatedReads,reopened=AppModel(root:root,defaults:defaults,libraryKeys:keys);await reopened.load()
        XCTAssertFalse(reopened.isLocked);XCTAssertEqual(keys.authenticatedReads,reads)
        await reopened.disableEncryption();XCTAssertNil(reopened.protection);XCTAssertEqual(keys.authenticatedReads,reads)
        _ = await reopened.flush();await reopened.store.closeProtectedLibrary()
    }
    func testSaveFailureSealsUnsavedEditsAndPreventsQuitUntilSafeRetry()async throws{
        let fault=LibraryWriteFault(),(model,_,root,_)=try await fixture(fault:fault)
        let id=try XCTUnwrap(model.selectedID);model.textChanged(id,text:"old saved");_ = try await enable(model)
        fault.set(true);model.textChanged(id,text:"unsaved private replacement");await model.lockBuffers()
        XCTAssertTrue(model.isLocked);XCTAssertTrue(model.buffers.isEmpty);let canQuit=await model.flush();XCTAssertFalse(canQuit)
        let onDisk=try Data(contentsOf:root.appendingPathComponent("Buffers/\(id.uuidString).json"));XCTAssertNil(onDisk.range(of:Data("unsaved private replacement".utf8)))
        fault.set(false);await model.unlockLibrary();XCTAssertEqual(model.current?.text,"unsaved private replacement");XCTAssertTrue(model.dirty.isEmpty)
        let disk=try await model.store.load();XCTAssertEqual(disk.buffers.first?.text,"unsaved private replacement");_ = await model.flush()
    }
    func testRepeatedLockPreservesUnsavedSnapshotAndRecoveryRestoresNewBufferNavigation()async throws{
        let fault=LibraryWriteFault(),(model,keys,_,_)=try await fixture(fault:fault)
        let recovery=try await enable(model);fault.set(true)
        model.create(title:"Unsaved new buffer",text:"retain private new source")
        let newID=try XCTUnwrap(model.selectedID),pins=model.pinnedIDs
        await model.lockBuffers();await model.lockBuffers();await model.lockBuffers()
        XCTAssertTrue(model.isLocked);XCTAssertTrue(model.buffers.isEmpty)
        let canQuit=await model.flush();XCTAssertFalse(canQuit)
        try keys.remove(try XCTUnwrap(model.protection));fault.set(false)
        await model.recoverLibrary(text:recovery,requireAuthentication:true)
        XCTAssertFalse(model.isLocked);XCTAssertEqual(model.selectedID,newID);XCTAssertEqual(model.pinnedIDs,pins)
        XCTAssertEqual(model.current?.text,"retain private new source");XCTAssertTrue(model.dirty.isEmpty)
        let loaded=try await model.store.load();XCTAssertEqual(loaded.buffers.first(where:{$0.id==newID})?.text,"retain private new source")
        _ = await model.flush()
    }
    func testRecoveryMissingLocalKeyAndWrongRecoveryPreservesDocuments()async throws{
        let(model,keys,root,_)=try await fixture();let id=try XCTUnwrap(model.selectedID);model.textChanged(id,text:"recover this source")
        let recovery=try await enable(model);let previous=try XCTUnwrap(model.protection);await model.lockBuffers();try keys.remove(previous)
        await model.unlockLibrary();XCTAssertTrue(model.isLocked)
        let file=root.appendingPathComponent("Buffers/\(id.uuidString).json"),before=try Data(contentsOf:file)
        await model.recoverLibrary(text:LibraryRecoveryKey().text,requireAuthentication:true)
        XCTAssertTrue(model.isLocked);XCTAssertTrue(try Data(contentsOf:file)==before);XCTAssertTrue(keys.entries.isEmpty)
        await model.recoverLibrary(text:recovery,requireAuthentication:true)
        XCTAssertFalse(model.isLocked);XCTAssertEqual(model.current?.text,"recover this source");XCTAssertEqual(keys.entries.count,1)
        XCTAssertTrue(model.protection?.requiresAuthentication==true);XCTAssertNotEqual(model.protection?.keyID,previous.keyID);_ = await model.flush()
    }
    func testChangingAuthenticationRequiresFreshAuthAndRemovesOldKeyOnlyAfterCommit()async throws{
        let(model,keys,_,_)=try await fixture();_ = try await enable(model);let previous=try XCTUnwrap(model.protection)
        keys.allowed=false;await model.changeAuthentication(true)
        XCTAssertEqual(model.protection?.keyID,previous.keyID);XCTAssertNotNil(keys.entries[previous.keychainAccount])
        keys.allowed=true;await model.changeAuthentication(true)
        XCTAssertTrue(model.protection?.requiresAuthentication==true);XCTAssertNil(keys.entries[previous.keychainAccount]);XCTAssertEqual(keys.entries.count,1)
        await model.disableEncryption();XCTAssertNil(model.protection);XCTAssertTrue(keys.entries.isEmpty);XCTAssertFalse(model.buffers.isEmpty);_ = await model.flush()
    }
    func testLateAuthenticationCannotUnlockAfterAnotherLockEvent()async throws{
        let(model,keys,_,_)=try await fixture();_ = try await enable(model);await model.changeAuthentication(true);await model.lockBuffers();keys.delay=true
        let unlock=Task{await model.unlockLibrary()}
        for _ in 0..<100 where !model.securityBusy {try await Task.sleep(for:.milliseconds(2))}
        await model.lockBuffers();await unlock.value
        XCTAssertTrue(model.isLocked);XCTAssertTrue(model.buffers.isEmpty)
        let retained = await model.store.hasActiveKey; XCTAssertFalse(retained, "Late key release")
    }
    func testSleepScreenAndSessionEventsAreObservedWithoutPostingGlobalNotifications()async throws{
        let workspace=NotificationCenter(),screen=NotificationCenter();var calls=0
        let observer=LibraryLockObserver(workspace:workspace,distributed:screen){calls+=1}
        workspace.post(name:NSWorkspace.willSleepNotification,object:nil)
        workspace.post(name:NSWorkspace.screensDidSleepNotification,object:nil)
        workspace.post(name:NSWorkspace.sessionDidResignActiveNotification,object:nil)
        screen.post(name:.init("com.apple.screenIsLocked"),object:nil)
        await observer.waitForTransitions();XCTAssertEqual(calls,4);withExtendedLifetime(observer){}
    }
    func testOffPolicyReopensOnlyAfterAllSystemBlockersClearWithoutAuthentication() async throws {
        let (model,keys,_,_) = try await fixture(); _ = try await enable(model)
        let id = model.selectedID; model.textChanged(id!,text:"retained source"); _ = await model.flush()
        let workspace=NotificationCenter(), screen=NotificationCenter(), before=keys.authenticatedReads
        keys.allowed=false // Any attempted authentication would fail this off-policy test.
        let observer=LibraryLockObserver(workspace:workspace,distributed:screen,resume:{await model.resumeLibraryAfterSystemEvent()}) {await model.lockBuffers()}
        workspace.post(name:NSWorkspace.willSleepNotification,object:nil)
        workspace.post(name:NSWorkspace.screensDidSleepNotification,object:nil)
        workspace.post(name:NSWorkspace.sessionDidResignActiveNotification,object:nil)
        screen.post(name:.init("com.apple.screenIsLocked"),object:nil)
        await observer.waitForTransitions();XCTAssertTrue(model.isLocked);XCTAssertTrue(model.buffers.isEmpty)
        workspace.post(name:NSWorkspace.didWakeNotification,object:nil)
        workspace.post(name:NSWorkspace.sessionDidBecomeActiveNotification,object:nil)
        workspace.post(name:NSWorkspace.screensDidWakeNotification,object:nil)
        await observer.waitForTransitions();XCTAssertTrue(model.isLocked)
        screen.post(name:.init("com.apple.screenIsUnlocked"),object:nil)
        await observer.waitForTransitions();XCTAssertFalse(model.isLocked)
        XCTAssertEqual(model.selectedID,id);XCTAssertEqual(model.current?.text,"retained source");XCTAssertEqual(keys.authenticatedReads,before)
        _ = await model.flush()
    }
    func testOnPolicyNeverReopensAutomaticallyAndEveryExplicitUnlockAuthenticates() async throws {
        let (model,keys,_,_) = try await fixture(); _ = try await enable(model);await model.changeAuthentication(true)
        let workspace=NotificationCenter(),screen=NotificationCenter(),before=keys.authenticatedReads
        let observer=LibraryLockObserver(workspace:workspace,distributed:screen,resume:{await model.resumeLibraryAfterSystemEvent()}) {await model.lockBuffers()}
        for (locked,unlocked) in [(NSWorkspace.willSleepNotification,NSWorkspace.didWakeNotification),(NSWorkspace.screensDidSleepNotification,NSWorkspace.screensDidWakeNotification),(NSWorkspace.sessionDidResignActiveNotification,NSWorkspace.sessionDidBecomeActiveNotification)] {
            workspace.post(name:locked,object:nil);workspace.post(name:unlocked,object:nil)
            await observer.waitForTransitions();XCTAssertTrue(model.isLocked);XCTAssertEqual(keys.authenticatedReads,before)
        }
        screen.post(name:.init("com.apple.screenIsLocked"),object:nil);screen.post(name:.init("com.apple.screenIsUnlocked"),object:nil)
        await observer.waitForTransitions();XCTAssertTrue(model.isLocked);XCTAssertEqual(keys.authenticatedReads,before)
        keys.allowed=false;await model.unlockLibrary();XCTAssertTrue(model.isLocked);XCTAssertEqual(keys.authenticatedReads,before+1)
        keys.allowed=true;await model.unlockLibrary();XCTAssertFalse(model.isLocked);XCTAssertEqual(keys.authenticatedReads,before+2)
        await model.lockBuffers();await model.unlockLibrary();XCTAssertFalse(model.isLocked);XCTAssertEqual(keys.authenticatedReads,before+3)
        _ = await model.flush()
    }
    func testNewLockCancelsPendingOffPolicyResumeAndDuplicateReturnEventsDoNotCancelIt() async throws {
        let (model,keys,_,_) = try await fixture();_ = try await enable(model)
        let workspace=NotificationCenter(),screen=NotificationCenter()
        let observer=LibraryLockObserver(workspace:workspace,distributed:screen,resume:{await model.resumeLibraryAfterSystemEvent()}) {await model.lockBuffers()}
        screen.post(name:.init("com.apple.screenIsLocked"),object:nil);await observer.waitForTransitions()
        keys.delayReads=true;keys.reading=false
        screen.post(name:.init("com.apple.screenIsUnlocked"),object:nil)
        for _ in 0..<100 where !keys.reading {try await Task.sleep(for:.milliseconds(2))}
        XCTAssertTrue(keys.reading)
        workspace.post(name:NSWorkspace.willSleepNotification,object:nil)
        await observer.waitForTransitions();XCTAssertTrue(model.isLocked);XCTAssertTrue(model.buffers.isEmpty)
        workspace.post(name:NSWorkspace.didWakeNotification,object:nil)
        workspace.post(name:NSWorkspace.screensDidWakeNotification,object:nil)
        screen.post(name:.init("com.apple.screenIsUnlocked"),object:nil)
        await observer.waitForTransitions();XCTAssertFalse(model.isLocked);XCTAssertEqual(keys.authenticatedReads,0)
        _ = await model.flush()
    }
    func testLockedAndStorageLayoutsBothThemesNormalAndMinimumWithoutRecoverySecretCapture()async throws{
        let(model,_,_,defaults)=try await fixture();_ = try await enable(model)
        for(scheme,name,width,height)in[(ColorScheme.light,"light-normal",1180.0,760.0),(.dark,"dark-normal",1180,760),(.light,"light-minimum",700,450),(.dark,"dark-minimum",700,450)]{
            for locked in [false,true]{
                if locked {await model.lockBuffers()}else if model.isLocked{await model.unlockLibrary()}
                model.showSettings = !locked;model.settingsPage = .storage
                let host=NSHostingController(rootView:MainView(model:model).defaultAppStorage(defaults).environment(\.colorScheme,scheme))
                let window=NSWindow(contentViewController:host);window.isReleasedWhenClosed=false;window.setContentSize(.init(width:width,height:height));window.appearance=NSAppearance(named:scheme == .dark ? .darkAqua:.aqua)
                host.view.layoutSubtreeIfNeeded();try await Task.sleep(for:.milliseconds(80))
                XCTAssertEqual(host.view.bounds.width,width,accuracy:0.5)
                if let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"],let bitmap=host.view.bitmapImageRepForCachingDisplay(in:host.view.bounds){
                    host.view.cacheDisplay(in:host.view.bounds,to:bitmap)
                    try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:output).appendingPathComponent("\(locked ? "locked":"protected-storage")-\(name).png"))
                }
                window.close()
            }
        }
        if model.isLocked {await model.unlockLibrary()};_ = await model.flush()
    }
    func testSecureEnclaveWrappedRepresentationAvailableWithoutPersistentEnclaveKey()throws{
        guard SecureEnclave.isAvailable else{throw XCTSkip("Secure Enclave not available on this hardware")}
        let original=try SecureEnclave.P256.KeyAgreement.PrivateKey(),other=P256.KeyAgreement.PrivateKey()
        let restored=try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation:original.dataRepresentation)
        let first=try original.sharedSecretFromKeyAgreement(with:other.publicKey).hkdfDerivedSymmetricKey(using:SHA256.self,salt:Data(),sharedInfo:Data(),outputByteCount:32)
        let second=try restored.sharedSecretFromKeyAgreement(with:other.publicKey).hkdfDerivedSymmetricKey(using:SHA256.self,salt:Data(),sharedInfo:Data(),outputByteCount:32)
        XCTAssertTrue(first.withUnsafeBytes{Data($0)}==second.withUnsafeBytes{Data($0)})
    }
}

extension LibrarySecurityTests {
    func testRotationRekeysHistoryAndAllCopiesWithPendingRetirement() async throws {
        let (model, keys, root, _) = try await fixture()
        let id = try XCTUnwrap(model.selectedID)
        model.textChanged(id, text: "historical text")
        let recovery = try await enable(model)
        let first = try XCTUnwrap(model.protection)
        let old = try XCTUnwrap(keys.entries[first.keychainAccount])
        keys.failRemoval = true
        await model.changeAuthentication(true)
        await model.configureVersions(enabled: true)
        let before = try XCTUnwrap(model.protection)
        let previous = try await model.store.versions(id)
        XCTAssertFalse(previous.isEmpty)
        model.textChanged(id, text: "current text")
        _ = await model.flush()
        let deleted = NoteBuffer(title: "trash", text: "deleted text")
        try await model.store.save(deleted)
        _ = try await model.store.delete(deleted)
        let path = "Recovery/example.damaged"
        let backup = root.appendingPathComponent("Migration Backups/old/Assets/note.txt")
        try FileManager.default.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        let originalBytes = Data("one-time import".utf8)
        try originalBytes.write(to: backup)
        try PrivateFiles.write(LibraryCipher.seal(Data("evidence".utf8), key: old, libraryID: first.libraryID, path: path),
                               to: root.appendingPathComponent(path))
        await model.rotateLibraryKey(recoveryText: recovery)
        let after = try XCTUnwrap(model.protection)
        XCTAssertNotEqual(before.keyID, after.keyID, model.securityStatus)
        XCTAssertEqual(try Data(contentsOf: backup), originalBytes)
        XCTAssertTrue(after.requiresAuthentication)
        XCTAssertNil(after.retiringKeyIDs)
        XCTAssertNotNil(keys.entries[first.keychainAccount])
        XCTAssertNotNil(keys.entries[before.keychainAccount])
        let fresh = try LibraryRecoveryKey(text: recovery).unwrap(after)
        XCTAssertNotEqual(old, fresh)
        for name in ["LibraryProtection.json", "LibraryProtection.json.previous"] {
            let header = try JSONDecoder().decode(LibraryProtection.self, from: Data(contentsOf: root.appendingPathComponent(name)))
            XCTAssertEqual(header, after)
            XCTAssertThrowsError(try header.validate(with: old))
        }
        for folder in ["Buffers", "Recently Deleted", "Recovery"] {
            let items = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            XCTAssertFalse(items.isEmpty)
            for file in items {
                let bytes = try Data(contentsOf: file)
                let relative = folder + "/" + file.lastPathComponent
                XCTAssertThrowsError(try LibraryCipher.open(bytes, key: old, libraryID: after.libraryID, path: relative))
                _ = try LibraryCipher.open(bytes, key: fresh, libraryID: after.libraryID, path: relative)
            }
        }
        let second = BufferStore(root: root)
        do { try await second.beginWriting(); XCTFail("Lease lost") } catch {}
        await model.lockBuffers()
        await model.unlockLibrary()
        XCTAssertEqual(model.current?.text, "current text")
        let trash = try await model.store.deleted()
        XCTAssertEqual(trash.first?.text, "deleted text")
        let archive = VersionArchive(root: root.appendingPathComponent("VersionHistory.git"), libraryID: first.libraryID, libraryKey: old)
        XCTAssertThrowsError(try archive.settings())
        let leftover = await model.store.pendingRotationCopy()
        XCTAssertNil(leftover)
        let versions = try await model.store.versions(id)
        XCTAssertEqual(versions.map(\.id), previous.map(\.id))
        let content = try await model.store.versionContent(XCTUnwrap(versions.last))
        XCTAssertEqual(content.text, "historical text")
        await model.lockBuffers()
        await model.recoverLibrary(text: recovery, requireAuthentication: true)
        XCTAssertEqual(model.current?.text, "current text")
    }

    func testRotationRejectsLinkedImportBackup() async throws {
        let (model, keys, root, _) = try await fixture()
        let recovery = try await enable(model)
        let original = model.protection
        let backup = root.appendingPathComponent("Migration Backups")
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: backup.appendingPathComponent("link"), withDestinationURL: root)
        await model.rotateLibraryKey(recoveryText: recovery)
        XCTAssertEqual(model.protection, original)
        XCTAssertEqual(keys.entries.count, 1)
        XCTAssertTrue(model.securityStatus.contains("Unsupported link"))
    }

    func testRotationRejectsWrongRecoveryAndDamagedFileBeforeCommit() async throws {
        let (model, keys, root, _) = try await fixture()
        let recovery = try await enable(model)
        let original = try XCTUnwrap(model.protection)
        await model.rotateLibraryKey(recoveryText: LibraryRecoveryKey().text)
        XCTAssertEqual(model.protection, original)
        let damaged = root.appendingPathComponent("Recovery/unreadable")
        try PrivateFiles.write(Data("invalid".utf8), to: damaged)
        await model.rotateLibraryKey(recoveryText: recovery)
        let stored = try await model.store.protectionStatus()
        XCTAssertEqual(stored, original)
        XCTAssertEqual(keys.entries.count, 1)
        XCTAssertTrue(model.canEdit)
        XCTAssertEqual(try Data(contentsOf: damaged), Data("invalid".utf8))
    }

    func testPendingCleanupSurvivesRecoveryAndRelaunchWithoutDeletingOldKeys() async throws {
        let (model, keys, root, defaults) = try await fixture()
        let id = try XCTUnwrap(model.selectedID)
        model.textChanged(id, text: "protected document")
        let recovery = try await enable(model)
        let original = try XCTUnwrap(model.protection)
        await model.lockBuffers()
        keys.failRemoval = true
        keys.removalFailure = "Ownership error (-25244)"
        await model.recoverLibrary(text: recovery, requireAuthentication: true)
        XCTAssertFalse(model.isLocked)
        XCTAssertEqual(model.current?.text, "protected document")
        XCTAssertTrue(model.securityStatus.contains("-25244"))
        XCTAssertEqual(model.protection?.retiringKeyIDs, [original.keyID])
        keys.failRemoval = false
        await model.lockBuffers()
        await model.recoverLibrary(text: recovery, requireAuthentication: true)
        XCTAssertFalse(model.isLocked)
        let replacement = try XCTUnwrap(model.protection)
        XCTAssertEqual(replacement.retiringKeyIDs?.count, 2)
        XCTAssertEqual(keys.entries.count, 3)
        model.textChanged(id, text: "edited after recovery")
        await model.lockBuffers()
        await model.store.closeProtectedLibrary()
        let reopened = AppModel(root: root, defaults: defaults, libraryKeys: keys)
        keys.allowed = false
        await reopened.load()
        XCTAssertTrue(reopened.isLocked)
        XCTAssertTrue(reopened.buffers.isEmpty)
        keys.allowed = true
        await reopened.unlockLibrary()
        XCTAssertTrue(reopened.canEdit)
        XCTAssertEqual(reopened.current?.text, "edited after recovery")
        XCTAssertEqual(reopened.protection, replacement)
        XCTAssertEqual(keys.entries.count, 3)
        await reopened.store.closeProtectedLibrary()
    }

    func testInterruptedRetirementRequiresExplicitRetry() async throws {
        let (model, keys, _, _) = try await fixture()
        _ = try await enable(model)
        keys.failRemoval = true
        await model.changeAuthentication(true)
        await model.lockBuffers()
        await model.unlockLibrary()
        XCTAssertFalse(model.isLocked)
        await model.retryKeyCleanup()
        XCTAssertFalse(model.isLocked)
        XCTAssertNotNil(model.protection?.retiringKeyIDs)
        XCTAssertEqual(keys.entries.count, 2)
        keys.failRemoval = false
        await model.retryKeyCleanup()
        XCTAssertNil(model.protection?.retiringKeyIDs)
        XCTAssertEqual(keys.entries.count, 1)
    }
    func testLostHeadersNeverPermitPlaintext() async throws {
        let (model, _, root, _) = try await fixture()
        _ = try await enable(model)
        for name in ["LibraryProtection.json.previous", "LibraryProtection.json"] {
            let file = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath:file.path) { try FileManager.default.removeItem(at:file) }
        }
        await model.lockBuffers()
        XCTAssertFalse(model.canEdit)
        do { try await model.store.save(NoteBuffer(text:"must not persist")); XCTFail("Write accepted") } catch {}
        await model.store.closeProtectedLibrary()
        do { _ = try await BufferStore(root:root).protectionStatus(); XCTFail("Missing headers accepted") } catch {}
    }
}

extension LibrarySecurityTests {
    func testStaleTrashCannotEraseRestoredHistory() async throws {
        let (model, _, _, _) = try await fixture()
        _ = try await enable(model)
        let note = try XCTUnwrap(model.current)
        try await model.store.configureVersionHistory(.init(enabled:true))
        try await model.store.checkpoint(note, reason:.saved)
        try await model.store.delete(note)
        let deleted = try await model.store.deleted()
        let obsolete = try XCTUnwrap(deleted.first)
        try await model.store.restore(obsolete)
        do {
            try await model.store.permanentlyDelete(obsolete, includingVersions:true)
            XCTFail("Deleted restored history")
        } catch {}
        let versions = try await model.store.versions(note.id)
        XCTAssertEqual(versions.count, 1)
    }
}
