import XCTest
import AppKit
import SwiftUI
import CryptoKit
@testable import PlainThingsCore
@testable import PlainThings

@MainActor final class GistPullTestKeys: LibraryKeyProvider {
    var authenticationAvailable=true
    var values:[String:SymmetricKey]=[:]
    func prepare(key:SymmetricKey,protection:LibraryProtection,requireAuthentication:Bool) async throws -> LibraryProtection {
        var value=protection;value.keyID=UUID();try value.authenticate(with:key);values[value.keychainAccount]=key;return value
    }
    func read(_ protection:LibraryProtection)async throws->SymmetricKey { let key=try XCTUnwrap(values[protection.keychainAccount]);try protection.validate(with:key);return key }
    func remove(_ protection:LibraryProtection)throws{values[protection.keychainAccount]=nil}
    func cancel(){}
}
@MainActor private final class PullReader {
    var text="remote",reads=0,waiting=false,delay=false,fail=false
    var continuation:CheckedContinuation<Void,Never>?
    var callback:(()->Void)?
    func read(_ link:RemoteBinding)async throws->RemoteText {
        reads+=1
        if delay { waiting=true;await withCheckedContinuation{continuation=$0};waiting=false }
        callback?()
        if fail {throw PlainError("Synthetic fetch failure")}
        var updated=link;updated.version=GitHubClient.digest(text);updated.localContentRevision=0
        return .init(text:text,binding:updated)
    }
    func resume(){delay=false;continuation?.resume();continuation=nil}
}
private final class PullWriteFault:@unchecked Sendable {
    let lock=NSLock(),gate=DispatchSemaphore(value:0)
    private var fail=false,block=false,entered=false
    func setFailure(){lock.withLock{fail=true}}
    func setBlock(){lock.withLock{block=true}}
    var hasEntered:Bool{lock.withLock{entered}}
    func check(_ stage:BufferWriteStage)throws {
        guard stage == .currentCopy else{return}
        let values=lock.withLock{()->(Bool,Bool) in if block {entered=true};return(fail,block)}
        if values.0{throw PlainError("Synthetic current-write failure")}
        if values.1{_ = gate.wait(timeout:.now()+3)}
    }
    func release(){lock.withLock{block=false};gate.signal()}
}
@MainActor final class GistPullModelTests:XCTestCase {
    private func fixture(fault:PullWriteFault?=nil)async throws->(AppModel,PullReader,URL,UserDefaults){
        _ = NSApplication.shared
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsPullModel-\(UUID())"),reader=PullReader()
        let suite="PlainThingsPull.\(UUID())",defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        let store=BufferStore(root:root,failureInjector:{stage,_ in try fault?.check(stage)})
        let model=AppModel(root:root,defaults:defaults,store:store,libraryKeys:GistPullTestKeys(),gistReader:{try await reader.read($0)})
        await model.load();let id=try XCTUnwrap(model.selectedID)
        model.textChanged(id,text:"base")
        model.mutate(id){$0.title="Local title";$0.language = .markdown;$0.remote = .init(kind:.gist,path:"note.md",gistID:"abc123",version:GitHubClient.digest("base"));$0.messages=[ChatMessage(role:"user",text:"keep conversation",provider:.apple,model:"local")]}
        await model.prepareEncryption();XCTAssertNotNil(model.encryptionSetup);await model.enableEncryption();await model.configureVersions(enabled:true)
        addTeardownBlock { fault?.release();await model.lockBuffers();await store.closeProtectedLibrary();UserDefaults(suiteName:suite)?.removePersistentDomain(forName:suite);try? FileManager.default.removeItem(at:root) }
        return(model,reader,root,defaults)
    }
    private func prepare(_ model:AppModel)async throws->GistPullReview {
        await model.prepareGistPull(id:"abc123",path:"note.md");return try XCTUnwrap(model.gistPullReview,model.gistPullStatus)
    }
    func testLinkedPullFormFitsLightDarkMinimumWindowAndScrolls()async throws {
        let(model,_,_,defaults)=try await fixture()
        model.gistPullStatus=String(repeating:"Local edits are protected. ",count:10)
        for (scheme,name) in [(ColorScheme.light,"light"),(.dark,"dark")] {
            let host=NSHostingController(rootView:GitHubView(model:model).defaultAppStorage(defaults).preferredColorScheme(scheme))
            let window=NSWindow(contentViewController:host);window.isReleasedWhenClosed=false
            window.appearance=NSAppearance(named:scheme == .light ? .aqua : .darkAqua);window.setContentSize(.init(width:640,height:420));window.orderFrontRegardless()
            host.view.layoutSubtreeIfNeeded();try await Task.sleep(for:.milliseconds(180))
            func descendants(_ view:NSView)->[NSView]{[view]+view.subviews.flatMap(descendants)}
            if let scroll=descendants(host.view).compactMap({$0 as? NSScrollView}).first,let document=scroll.documentView {
                document.scroll(.init(x:0,y:max(0,document.bounds.height-scroll.contentView.bounds.height)));scroll.reflectScrolledClipView(scroll.contentView)
            }
            host.view.layoutSubtreeIfNeeded();try await Task.sleep(for:.milliseconds(70))
            XCTAssertEqual(host.view.bounds.width,640,accuracy:1);XCTAssertEqual(host.view.bounds.height,420,accuracy:1)
            XCTAssertLessThanOrEqual(host.view.fittingSize.width,641)
            if let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
                let bitmap=try XCTUnwrap(host.view.bitmapImageRepForCachingDisplay(in:host.view.bounds));host.view.cacheDisplay(in:host.view.bounds,to:bitmap)
                try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:URL(fileURLWithPath:output).appendingPathComponent("gist-linked-pull-\(name)-minimum.png"))
            }
            window.close()
        }
    }
    func testPullPreservesMetadataPinsAndNativeUndoWhileBaselineProtectsLaterEdits()async throws {
        let(model,reader,_,_)=try await fixture();let original=try XCTUnwrap(model.current),pins=model.pinnedIDs
        let view=NSView(frame:.init(x:0,y:0,width:700,height:400)),coordinator=NativeEditor.Coordinator(model:model)
        coordinator.render(original,in:view);let editor=try XCTUnwrap(model.editorSessions.scrollViews[original.id]?.documentView as? PlainTextView)
        let review=try await prepare(model);await model.applyGistPull(review)
        let pulled=try XCTUnwrap(model.current);XCTAssertEqual(pulled.text,"remote");XCTAssertEqual(pulled.messages,original.messages)
        XCTAssertEqual(pulled.title,original.title);XCTAssertEqual(pulled.language,original.language);XCTAssertEqual(model.pinnedIDs,pins)
        XCTAssertEqual(pulled.remote?.version,GitHubClient.digest("remote"));let stored=try await model.store.load();XCTAssertEqual(stored.buffers.first,pulled)
        coordinator.render(pulled,in:view);XCTAssertEqual(editor.string,"remote");XCTAssertEqual(editor.undoManager?.undoActionName,"Pull Gist Changes")
        editor.undoManager?.undo();XCTAssertEqual(model.current?.text,"base")
        XCTAssertEqual(model.current?.remote?.version,GitHubClient.digest("remote"))
        reader.text="third";let conflict=try await prepare(model);XCTAssertEqual(conflict.disposition,.conflict)
        await model.applyGistPull(conflict);XCTAssertEqual(model.current?.text,"base")
    }
    func testConflictImportKeepsOriginalAndUnchangedRemoteDoesNotCreateCheckpoint()async throws {
        let(model,reader,_,_)=try await fixture();let original=try XCTUnwrap(model.current)
        model.textChanged(original.id,text:"local edits");reader.text="base"
        let before=try await model.store.versions(original.id);await model.prepareGistPull(id:"abc123",path:"note.md")
        XCTAssertNil(model.gistPullReview);let after=try await model.store.versions(original.id);XCTAssertEqual(after,before)
        XCTAssertEqual(model.current?.text,"local edits")
        reader.text="remote";let conflict=try await prepare(model);XCTAssertFalse(conflict.canApply)
        model.importReviewedGist(conflict);XCTAssertEqual(model.current?.text,"remote");XCTAssertNotEqual(model.selectedID,original.id)
        XCTAssertEqual(model.buffers.first{$0.id==original.id}?.text,"local edits")
    }
    func testLocalMetadataLinkAndRemoteChangesAfterReviewAreRejected()async throws {
        for change in ["text","metadata","link","remote"] {
            let(model,reader,_,_)=try await fixture();let review=try await prepare(model)
            switch change {
            case "text":model.textChanged(review.source.id,text:"later local edit")
            case "metadata":model.mutate(review.source.id){$0.title="Later title"}
            case "link":model.mutate(review.source.id){$0.remote?.gistID="def456"}
            default:reader.text="later remote"
            }
            let expected=model.current;await model.applyGistPull(review);XCTAssertEqual(model.current,expected)
            XCTAssertFalse(model.gistPullStatus.isEmpty)
            let versions=try await model.store.versions(review.source.id);XCTAssertFalse(versions.contains{$0.label=="Before Gist Pull"})
        }
    }
    func testLockAndNavigationDuringFetchInvalidateLateResults()async throws {
        for lock in [false,true] {
            let(model,reader,_,_)=try await fixture();reader.delay=true
            let task=Task{await model.prepareGistPull(id:"abc123",path:"note.md")}
            for _ in 0..<100 where !reader.waiting{try await Task.sleep(for:.milliseconds(2))}
            if lock{await model.lockBuffers();XCTAssertTrue(model.isLocked)}
            else{let id=try XCTUnwrap(model.selectedID);model.create(title:"Other");model.select(id)}
            reader.resume();await task.value;XCTAssertNil(model.gistPullReview)
            if lock{await model.unlockLibrary()}
            XCTAssertEqual(model.current?.text,"base")
        }
    }
    func testCheckpointAndSaveFailuresKeepLocalBufferAndBaseline()async throws {
        for failure in ["checkpoint","save","fetch"] {
            let fault=PullWriteFault(),(model,reader,root,_)=try await fixture(fault:fault)
            let review=try await prepare(model),original=model.current
            if failure=="checkpoint"{try Data("damaged".utf8).write(to:root.appendingPathComponent("VersionHistory.git/settings.enc"))}
            else if failure=="save"{fault.setFailure()}
            else{reader.fail=true}
            await model.applyGistPull(review);XCTAssertEqual(model.current,original)
            let disk=try await model.store.load();XCTAssertEqual(disk.buffers.first,original)
        }
    }
    func testLockDuringCommittedWriteReconcilesBeforeShieldScrubs()async throws {
        let fault=PullWriteFault(),(model,_,_,_)=try await fixture(fault:fault),review=try await prepare(model)
        fault.setBlock();let pull=Task{await model.applyGistPull(review)}
        for _ in 0..<200 where !fault.hasEntered{try await Task.sleep(for:.milliseconds(2))}
        XCTAssertTrue(fault.hasEntered);XCTAssertFalse(model.canEdit)
        let locking=Task{await model.lockBuffers()}
        for _ in 0..<100 where !model.isShielded{try await Task.sleep(for:.milliseconds(2))}
        XCTAssertTrue(model.isShielded);pull.cancel();fault.release();await pull.value;await locking.value
        XCTAssertTrue(model.isLocked);XCTAssertTrue(model.buffers.isEmpty);XCTAssertNil(model.gistPullReview)
        await model.unlockLibrary();XCTAssertEqual(model.current?.text,"remote")
        XCTAssertEqual(model.current?.remote?.version,GitHubClient.digest("remote"))
    }
    func testDisabledHistoryAndWrongSelectedFileNeverFetchOrOverwrite()async throws {
        let(model,reader,_,_)=try await fixture();let original=model.current
        await model.prepareGistPull(id:"abc123",path:"wrong.md");XCTAssertEqual(reader.reads,0)
        model.activeRequest=UUID()
        await model.prepareGistPull(id:"abc123",path:"note.md");XCTAssertEqual(reader.reads,0);XCTAssertTrue(model.gistPullStatus.contains("Stop AI"))
        model.activeRequest=nil
        await model.configureVersions(enabled:false)
        await model.prepareGistPull(id:"abc123",path:"note.md");XCTAssertEqual(reader.reads,0);XCTAssertEqual(model.current,original)
    }
}
