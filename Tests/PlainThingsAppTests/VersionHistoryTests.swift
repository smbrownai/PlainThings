import XCTest
import AppKit
import SwiftUI
import CryptoKit
@testable import PlainThingsCore
@testable import PlainThings

@MainActor private final class VersionTestKeys: LibraryKeyProvider {
    var authenticationAvailable = true
    var keys: [String: SymmetricKey] = [:]
    func read(_ protection: LibraryProtection) async throws -> SymmetricKey { guard let key=keys[protection.keychainAccount] else { throw PlainError("No fixture key") };try protection.validate(with:key);return key }
    func prepare(key:SymmetricKey,protection:LibraryProtection,requireAuthentication:Bool) async throws -> LibraryProtection {
        var value=protection;value.keyID=UUID();value.requiresAuthentication=false;value.keyWrappingPublicKey=nil;value.wrappedLibraryKey=nil
        try value.authenticate(with:key);keys[value.keychainAccount]=key;return value
    }
    func remove(_ protection:LibraryProtection)throws{keys[protection.keychainAccount]=nil}
    func cancel(){}
}
@MainActor final class VersionHistoryTests: XCTestCase {
    private func fixture() async throws -> (AppModel,URL) {
        _ = NSApplication.shared
        let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("PlainThingsAppVersions-\(UUID())")
        let suite="PlainThings.VersionTests.\(UUID())",defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        let model=AppModel(root:root,defaults:defaults,credentialProvider:{_ in XCTFail("No credential access expected");return ""},libraryKeys:VersionTestKeys())
        await model.load();let id=try XCTUnwrap(model.selectedID);model.textChanged(id,text:"first version 🦊")
        await model.prepareEncryption();XCTAssertNotNil(model.encryptionSetup);await model.enableEncryption()
        XCTAssertNotNil(model.protection);await model.configureVersions(enabled:true)
        XCTAssertTrue(model.versionState.settings.enabled,model.versionStatus)
        addTeardownBlock { await model.lockBuffers();await model.store.closeProtectedLibrary();UserDefaults(suiteName:suite)?.removePersistentDomain(forName:suite);try? FileManager.default.removeItem(at:root) }
        return(model,root)
    }
    func testNativeGistHistoryAndStorageLayouts() async throws {
        let (model,_) = try await fixture()
        let suite = "PlainThings.VersionLayout.\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppPreferences.registerDefaults(in: defaults)
        let long = String(repeating: "Readable working notes and research ", count: 9)
        let json: [String: Any] = ["id": "synthetic-id", "description": long, "public": false, "files": [long + ".txt": ["filename": long + ".txt"]]]
        let gist = try JSONDecoder().decode(GistSummary.self, from: JSONSerialization.data(withJSONObject: json))
        for (appearance, scheme, name) in [(NSAppearance.Name.aqua,ColorScheme.light,"light"),(.darkAqua,.dark,"dark")] {
            for new in [false,true] {
                let host = NSHostingController(rootView: GitHubView(model:model,initialGists:[gist],initialKind:.gist,initialGistID:new ? "" : gist.id,creatingNew:new).defaultAppStorage(defaults).preferredColorScheme(scheme))
                let window = NSWindow(contentViewController:host); window.isReleasedWhenClosed=false; window.appearance=NSAppearance(named:appearance)
                window.setContentSize(.init(width:640,height:420)); window.orderFrontRegardless(); host.view.layoutSubtreeIfNeeded()
                try await Task.sleep(for:.milliseconds(160)); host.view.layoutSubtreeIfNeeded()
                XCTAssertEqual(host.view.bounds.width,640,accuracy:1);XCTAssertEqual(host.view.bounds.height,420,accuracy:1)
                XCTAssertLessThanOrEqual(host.view.fittingSize.width,641)
                try export(host.view,"gist-\(name)-\(new ? "new" : "existing")")
                window.close()
            }
            defaults.set(scheme == .dark ? "Dark" : "Light",forKey:"appearance")
            for (width,height,size) in [(1180.0,760.0,"normal"),(700.0,450.0,"minimum")] {
                for page in ["history","storage"] {
                    if page == "history" { model.openVersions(try XCTUnwrap(model.selectedID));await model.loadVersions(try XCTUnwrap(model.selectedID)) }
                    else { model.openSettings(.storage) }
                    let host=NSHostingController(rootView:MainView(model:model).defaultAppStorage(defaults))
                    let window=NSWindow(contentViewController:host);window.isReleasedWhenClosed=false;window.appearance=NSAppearance(named:appearance)
                    window.setContentSize(.init(width:width,height:height));host.view.layoutSubtreeIfNeeded();try await Task.sleep(for:.milliseconds(180))
                    if page == "history",let item=model.versionEntries.first { await model.previewVersion(item) }
                    host.view.layoutSubtreeIfNeeded();try await Task.sleep(for:.milliseconds(70))
                    XCTAssertEqual(host.view.bounds.width,width,accuracy:1);XCTAssertEqual(host.view.bounds.height,height,accuracy:1)
                    try export(host.view,"versions-\(page)-\(name)-\(size)");window.close()
                }
            }
        }
        model.closeSettings();model.closeVersions()
    }
    private func export(_ view:NSView,_ name:String)throws {
        guard let path=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] else{return}
        let rep=try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in:view.bounds));view.cacheDisplay(in:view.bounds,to:rep)
        try XCTUnwrap(rep.representation(using:.png,properties:[:])).write(to:URL(fileURLWithPath:path).appendingPathComponent(name+".png"))
    }
    func testRestoreIsUndoableAfterHistoryUnmountAndRetainsMessagesAndRemote() async throws {
        let(model,_)=try await fixture();let id=try XCTUnwrap(model.selectedID)
        let firstList=try await model.store.versions(id),first=try XCTUnwrap(firstList.first)
        let container=NSView(frame:.init(x:0,y:0,width:700,height:400)),coordinator=NativeEditor.Coordinator(model:model)
        coordinator.render(try XCTUnwrap(model.current),in:container)
        let text=try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        text.insertText("current",replacementRange:.init(location:0,length:(text.string as NSString).length))
        model.mutate(id){note in note.messages=[ChatMessage(role:"user",text:"keep conversation",provider:.apple,model:"local")];note.remote = .init(kind:.gist,path:"note.txt",gistID:"not-real",version:"abc")}
        NativeEditor.dismantleNSView(container,coordinator:coordinator)
        model.openVersions(id);await model.loadVersions(id);await model.previewVersion(first)
        XCTAssertEqual(model.versionPreview?.text,"first version 🦊")
        await model.restoreVersion(first);XCTAssertEqual(model.current?.text,"first version 🦊")
        XCTAssertEqual(model.current?.messages.first?.text,"keep conversation");XCTAssertEqual(model.current?.remote?.gistID,"not-real")
        let remount=NativeEditor.Coordinator(model:model);remount.render(try XCTUnwrap(model.current),in:container)
        XCTAssertEqual(text.string,"first version 🦊");text.undoManager?.undo()
        XCTAssertEqual(text.string,"current");XCTAssertEqual(model.current?.text,"current")
        let list=try await model.store.versions(id);XCTAssertTrue(list.contains{$0.reason == .beforeRestore})
    }
    func testHistoryFailureDoesNotFailAutosaveAndLockScrubsPreviews() async throws {
        let(model,root)=try await fixture();let id=try XCTUnwrap(model.selectedID)
        model.openVersions(id);await model.loadVersions(id);let record=try XCTUnwrap(model.versionEntries.first)
        await model.previewVersion(record);XCTAssertNotNil(model.versionPreview)
        try Data("damaged".utf8).write(to:root.appendingPathComponent("VersionHistory.git/settings.enc"))
        model.textChanged(id,text:"still saved");await model.automaticVersion(id,now:Date().addingTimeInterval(120))
        XCTAssertTrue(model.versionStatus.contains("retry"));let saved=await model.flush();XCTAssertTrue(saved)
        let loaded=try await model.store.load();XCTAssertEqual(loaded.buffers.first?.text,"still saved")
        await model.lockBuffers();XCTAssertNil(model.versionTarget);XCTAssertNil(model.versionPreview);XCTAssertTrue(model.versionEntries.isEmpty)
        await model.unlockLibrary();XCTAssertEqual(model.current?.text,"still saved");XCTAssertTrue(model.versionState.exists)
    }
    func testAIApplyCapturesPreChangeAndNewBufferRestoreKeepsOriginal() async throws {
        let(model,_)=try await fixture();let current=try XCTUnwrap(model.current)
        let target=AIEditTargets(buffer:current,selection:.init(location:0,length:0))
        let message=ChatMessage(role:"assistant",text:"AI output",provider:.apple,model:"local",source:target.wholeBuffer,editTargets:target)
        model.apply(message,action: .buffer)
        for _ in 0..<100 where model.current?.text != "AI output" { try await Task.sleep(for:.milliseconds(5)) }
        XCTAssertEqual(model.current?.text,"AI output")
        let versions=try await model.store.versions(current.id),before=try XCTUnwrap(versions.first{$0.reason == .beforeAI})
        let content=try await model.store.versionContent(before);XCTAssertEqual(content.text,current.text)
        await model.restoreVersion(before,asNew:true)
        XCTAssertNotEqual(model.selectedID,current.id);XCTAssertEqual(model.current?.text,current.text)
        XCTAssertEqual(model.buffers.first{$0.id==current.id}?.text,"AI output")
    }
    func testPermanentlyDeletedBufferCanBeRecoveredFromArchiveCatalog() async throws {
        let(model,_)=try await fixture();let original=try XCTUnwrap(model.current)
        await model.delete(original)
        let deleted=try await model.store.deleted(),removed=try XCTUnwrap(deleted.first{$0.id == original.id})
        try await model.permanentlyDelete(removed,includingVersions:false)
        await model.openVersionCatalog()
        XCTAssertTrue(model.versionCatalog.contains{$0.bufferID == original.id})
        model.openVersions(original.id);await model.loadVersions(original.id)
        let record=try XCTUnwrap(model.versionEntries.first)
        await model.restoreVersion(record,asNew:true)
        XCTAssertNotEqual(model.selectedID,original.id);XCTAssertEqual(model.current?.text,original.text)
        XCTAssertFalse(model.buffers.contains{$0.id == original.id})
    }
    func testPauseRetainsHistoryAndArchiveRemovalAllowsDecryption() async throws {
        let(model,_)=try await fixture();let id=try XCTUnwrap(model.selectedID)
        await model.configureVersions(enabled:false);XCTAssertTrue(model.versionState.exists)
        let versions=try await model.store.versions(id);XCTAssertEqual(versions.count,1)
        await model.disableEncryption();XCTAssertNotNil(model.protection)
        await model.removeAllVersions();XCTAssertFalse(model.versionState.exists)
        await model.disableEncryption();XCTAssertNil(model.protection)
    }
}

extension VersionHistoryTests {
    func testOnlyVersionableChangesScheduleHistory() async throws {
        let (model,_) = try await fixture()
        let id = try XCTUnwrap(model.selectedID)
        await model.lockBuffers()
        await model.unlockLibrary()
        XCTAssertEqual(model.pendingVersions, 0)
        model.mutate(id) { $0.messages.append(.init(role:"assistant",text:"delta",provider:.apple,model:"test")) }
        XCTAssertEqual(model.pendingVersions, 0)
        model.mutate(id) { $0.title = "New title" }
        XCTAssertEqual(model.pendingVersions, 1)
        await model.automaticVersion(id)
        XCTAssertEqual(model.pendingVersions, 1)
        await model.automaticVersion(id,now:Date().addingTimeInterval(65))
        XCTAssertEqual(model.pendingVersions, 0)
        model.mutate(id) { $0.language = .swift }
        XCTAssertEqual(model.pendingVersions, 1)
    }
    func testHistoryDeadlineAndBatching() {
        let start = Date(), id = UUID()
        var schedule = HistorySchedule()
        schedule.changed(id,now:start)
        XCTAssertEqual(schedule.next?.value.due,start.addingTimeInterval(30))
        schedule.deferUntil(id,start.addingTimeInterval(60))
        XCTAssertEqual(schedule.next?.value.due,start.addingTimeInterval(60))
        for t in stride(from:20,through:290,by:10) { schedule.changed(id,now:start.addingTimeInterval(Double(t))) }
        XCTAssertEqual(schedule.next?.value.due,start.addingTimeInterval(300))
        var batch = ResponseBatch()
        for _ in 0..<100 { batch.accept(.text("discard"),for:id) }
        batch.accept(.snapshot("replacement"),for:id)
        batch.accept(.text("!"),for:id)
        batch.accept(.completed,for:id)
        XCTAssertTrue(batch.complete && batch.replace)
        XCTAssertEqual(batch.text,"replacement!")
    }
}

extension VersionHistoryTests {
    func testIdleLibrariesHaveNoQueuedCheckpoints() async throws {
        guard ProcessInfo.processInfo.environment["PLAINTHINGS_PERFORMANCE"] == "1" else { throw XCTSkip("Opt-in library benchmark") }
        let (model,_) = try await fixture()
        for count in [100,1000] {
            for index in model.buffers.count..<count {
                try await model.store.save(NoteBuffer(title:"test \(index)"))
            }
            await model.lockBuffers()
            await model.unlockLibrary()
            XCTAssertEqual(model.buffers.count,count)
            XCTAssertEqual(model.pendingVersions,0)
            for note in model.buffers.prefix(100) { model.pin(note.id) }
            XCTAssertTrue(model.pinnedIDs.allSatisfy { model.buffer($0)?.id == $0 })
        }
    }
}
