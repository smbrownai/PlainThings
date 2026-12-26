import XCTest
import AppKit
import UniformTypeIdentifiers
@testable import PlainThingsCore
@testable import PlainThings

private final class ImportGate:@unchecked Sendable {
    let lock=NSLock(),semaphore=DispatchSemaphore(value:0)
    private var started=false,count=0
    var entered:Bool{lock.withLock{started}}
    var reads:Int{lock.withLock{count}}
    func read(_ url:URL)throws->ImportedDocument {
        lock.withLock{started=true;count+=1};_ = semaphore.wait(timeout:.now()+3)
        return .init(title:"Late content",text:"must not appear",language:.plainText)
    }
    func release(){semaphore.signal()}
}
private final class ProviderGate:@unchecked Sendable {
    let lock=NSLock()
    private var completion:((Data?,(any Error)?)->Void)?
    var waiting:Bool{lock.withLock{completion != nil}}
    func set(_ completion:@escaping(Data?,(any Error)?)->Void){lock.withLock{self.completion=completion}}
    func finish(_ data:Data){let action=lock.withLock{()->((Data?,(any Error)?)->Void)? in let value=completion;completion=nil;return value};action?(data,nil)}
}
@MainActor private final class ImportDrag:NSObject,NSDraggingInfo {
    let draggingPasteboard:NSPasteboard
    init(_ pasteboard:NSPasteboard){draggingPasteboard=pasteboard}
    var draggingDestinationWindow:NSWindow?{nil}
    var draggingSourceOperationMask:NSDragOperation{.copy}
    var draggingLocation:NSPoint{.zero}
    var draggedImageLocation:NSPoint{.zero}
    nonisolated var draggedImage:NSImage?{nil}
    var draggingSource:Any?{nil}
    var draggingSequenceNumber:Int{1}
    var draggingFormation:NSDraggingFormation = .none
    var animatesToDestination=false
    var numberOfValidItemsForDrop=1
    var springLoadingHighlight:NSSpringLoadingHighlight{.none}
    func slideDraggedImage(to screenPoint:NSPoint){}
    nonisolated override func namesOfPromisedFilesDropped(atDestination dropDestination:URL)->[String]?{nil}
    func resetSpringLoading(){}
    func enumerateDraggingItems(options enumOpts:NSDraggingItemEnumerationOptions,for view:NSView?,classes classArray:[AnyClass],searchOptions:[NSPasteboard.ReadingOptionKey:Any],using block:(NSDraggingItem,Int,UnsafeMutablePointer<ObjCBool>)->Void){}
}
@MainActor final class DocumentImportModelTests:XCTestCase {
    private var fixtures:URL{URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/WordImport")}
    private func fixture(reader:@escaping @Sendable(URL)throws->ImportedDocument={try DocumentImport.read($0)})async throws->(AppModel,URL){
        _ = NSApplication.shared
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsImportModel-\(UUID())"),suite="PlainThingsImport.\(UUID())",defaults=try XCTUnwrap(UserDefaults(suiteName:suite))
        let model=AppModel(root:root,defaults:defaults,libraryKeys:GistPullTestKeys(),documentReader:reader)
        await model.load();model.textChanged(try XCTUnwrap(model.selectedID),text:"existing text")
        addTeardownBlock{_ = await model.flushForTermination();await model.store.closeProtectedLibrary();UserDefaults(suiteName:suite)?.removePersistentDomain(forName:suite);try? FileManager.default.removeItem(at:root)}
        return(model,root)
    }
    func testMixedImportsCreatePinnedBuffersAndKeepOriginalAndSourceBytes()async throws{
        let(model,_)=try await fixture(),original=try XCTUnwrap(model.current),doc=fixtures.appendingPathComponent("body.docx"),txt=fixtures.appendingPathComponent("expected.txt"),bad=fixtures.appendingPathComponent("malformed.docx")
        let bytes=try Data(contentsOf:doc),token=try XCTUnwrap(model.fileImportToken)
        XCTAssertTrue(model.importDocumentURLs([doc,txt,bad],token:token,drop:true));await model.waitForFileImports()
        XCTAssertFalse(model.fileImportBusy);XCTAssertEqual(model.buffers.count,3);XCTAssertEqual(model.buffers.first{$0.id==original.id},original)
        XCTAssertEqual(model.buffers[1].title,"body");XCTAssertEqual(model.buffers[1].language,.plainText)
        XCTAssertEqual(model.buffers[2].text,model.buffers[1].text);XCTAssertTrue(model.buffers.dropFirst().allSatisfy{model.isPinned($0.id)})
        XCTAssertTrue(model.error?.contains("malformed.docx") == true);XCTAssertEqual(try Data(contentsOf:doc),bytes)
        let flushed=await model.flush();XCTAssertTrue(flushed);let loaded=try await model.store.load();XCTAssertEqual(loaded.buffers.count,3)
    }
    func testNativeEditorFileDropCreatesNewBufferWithoutInsertingPathOrChangingUndo()async throws{
        let(model,_)=try await fixture(),original=try XCTUnwrap(model.current)
        let container=NSView(frame:.init(x:0,y:0,width:700,height:400)),coordinator=NativeEditor.Coordinator(model:model)
        coordinator.render(original,in:container);let text=try XCTUnwrap(model.editorSessions.scrollViews[original.id]?.documentView as? PlainTextView)
        text.undoManager?.removeAllActions()
        let board=NSPasteboard.withUniqueName();defer{board.clearContents()}
        XCTAssertTrue(board.writeObjects([fixtures.appendingPathComponent("body.docx") as NSURL]))
        let drag=ImportDrag(board)
        XCTAssertEqual(text.draggingEntered(drag),.copy);XCTAssertTrue(text.prepareForDragOperation(drag));XCTAssertTrue(text.performDragOperation(drag))
        await model.waitForFileImports();XCTAssertEqual(text.string,original.text);XCTAssertFalse(text.undoManager?.canUndo ?? true)
        XCTAssertEqual(model.buffers.count,2);XCTAssertEqual(model.current?.title,"body")
        board.clearContents();board.setString(original.id.uuidString,forType:NSPasteboard.PasteboardType(UTType.quickAccessBuffer.identifier))
        XCTAssertFalse(FileDropURLs.containsFiles(board));XCTAssertTrue(FileDropURLs.read(board).isEmpty)
    }
    func testLateDecoderCannotImportAfterLockAndUnlock()async throws{
        let gate=ImportGate(),(model,_)=try await fixture(reader:{try gate.read($0)})
        await model.prepareEncryption();await model.enableEncryption();let original=model.buffers,token=try XCTUnwrap(model.fileImportToken)
        XCTAssertTrue(model.importDocumentURLs([fixtures.appendingPathComponent("body.docx")],token:token,drop:true))
        for _ in 0..<100 where !gate.entered{try await Task.sleep(for:.milliseconds(2))};XCTAssertTrue(gate.entered)
        await model.lockBuffers();XCTAssertTrue(model.isLocked);XCTAssertNil(model.fileImportToken)
        await model.unlockLibrary();XCTAssertNotEqual(model.fileImportToken,token);gate.release()
        try await Task.sleep(for:.milliseconds(80));XCTAssertEqual(model.buffers,original)
    }
    func testLateURLProviderIsDiscardedBeforeFileRead()async throws{
        let gate=ProviderGate(),counter=ImportGate(),(model,_)=try await fixture(reader:{try counter.read($0)})
        await model.prepareEncryption();await model.enableEncryption();let original=model.buffers,token=try XCTUnwrap(model.fileImportToken)
        let provider=NSItemProvider();provider.registerDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier,visibility:.all){completion in gate.set(completion);return nil}
        XCTAssertTrue(model.importDropProviders([provider],token:token))
        for _ in 0..<100 where !gate.waiting{try await Task.sleep(for:.milliseconds(2))};XCTAssertTrue(gate.waiting)
        await model.lockBuffers();await model.unlockLibrary();gate.finish(fixtures.appendingPathComponent("body.docx").dataRepresentation)
        try await Task.sleep(for:.milliseconds(80));XCTAssertEqual(counter.reads,0);XCTAssertEqual(model.buffers,original)
    }
    func testLockedAndUnsupportedDropsAreRejected()async throws{
        let(model,_)=try await fixture();let token=try XCTUnwrap(model.fileImportToken)
        XCTAssertFalse(model.importDocumentURLs([URL(string:"https://example.com/file.txt")!],token:token,drop:true))
        XCTAssertFalse(model.importDocumentURLs([fixtures.appendingPathComponent("image.png")],token:token,drop:true))
        await model.prepareEncryption();await model.enableEncryption();await model.lockBuffers()
        XCTAssertFalse(model.importDocumentURLs([fixtures.appendingPathComponent("body.docx")],token:token,drop:true))
        XCTAssertTrue(model.buffers.isEmpty)
    }
}
