import XCTest
import AppKit
@testable import PlainThingsCore
@testable import PlainThings

@MainActor final class CursorReturnTests: XCTestCase {
    func testReturnCaretDoesNotMoveBackToPreviousLineDuringHighlightAndRender() async throws {
        _ = NSApplication.shared
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsReturn-\(UUID())"),suite="PlainThingsReturn.\(UUID())"
        let defaults=UserDefaults(suiteName:suite)!
        let model=AppModel(root:root,defaults:defaults);await model.load()
        addTeardownBlock{try? FileManager.default.removeItem(at:root);UserDefaults(suiteName:suite)?.removePersistentDomain(forName:suite)}
        let id=try XCTUnwrap(model.selectedID)
        model.textChanged(id,text:String(repeating:"A synthetic paragraph with ordinary text and enough words to wrap across the editor. ",count:5)+"\n\n"+String(repeating:"Another synthetic paragraph for insertion and layout. ",count:6))
        let container=NSView(frame:NSRect(x:0,y:0,width:900,height:650)),window=ReturnKeyWindow(contentRect:container.frame,styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.contentView=container
        let coordinator=NativeEditor.Coordinator(model:model)
        let config=EditorConfiguration(fontSize:16,cursorShape:.block,cursorBlinkRate:.off)
        coordinator.render(try XCTUnwrap(model.current),in:container,configuration:config)
        container.layoutSubtreeIfNeeded();try await Task.sleep(for:.milliseconds(200))
        let scroll=try XCTUnwrap(model.editorSessions.scrollViews[id]),text=try XCTUnwrap(scroll.documentView as? PlainTextView)
        XCTAssertTrue(window.makeFirstResponder(text));text.setSelectedRange(.init(location:text.string.utf16.count,length:0))
        text.updateInsertionPointStateAndRestartTimer(true)
        let cursor=try XCTUnwrap(text.subviews.first{$0 is EditorCursorView})
        var records:[[String:Any]]=[]
        for press in 0..<5 {
            let event=try XCTUnwrap(NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36))
            text.keyDown(with:event)
            let layout = try XCTUnwrap(text.layoutManager)
            let padding = try XCTUnwrap(text.textContainer).lineFragmentPadding
            func checkInsertionLine(_ phase: String) {
                let line = layout.extraLineFragmentRect
                XCTAssertGreaterThan(line.height, 0, phase)
                XCTAssertEqual(cursor.frame.minX, text.textContainerOrigin.x + line.minX + padding,
                               accuracy: 0.5, phase)
                XCTAssertEqual(cursor.frame.minY, text.textContainerOrigin.y + line.minY,
                               accuracy: 0.5, phase)
            }
            checkInsertionLine("Return \(press), before render")
            coordinator.render(try XCTUnwrap(model.current),in:container,configuration:config)
            let expectedPosition=text.string.utf16.count
            for sample in 0..<60 {
                records.append(["press":press,"sample":sample,"y":cursor.frame.minY,"height":cursor.frame.height,"selection":text.selectedRange().location,"expected_selection":expectedPosition,"hidden":cursor.isHidden])
                XCTAssertEqual(text.selectedRange(),NSRange(location:expectedPosition,length:0))
                checkInsertionLine("Return \(press), sample \(sample)")
                try await Task.sleep(for:.milliseconds(5))
            }
        }
        if let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
            try JSONSerialization.data(withJSONObject:records,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:output).appendingPathComponent("cursor-return-samples.json"))
        }
        _ = await model.flush();window.contentView=nil
    }
}
private final class ReturnKeyWindow:NSWindow { override var isKeyWindow:Bool{true} }

extension CursorReturnTests {
    func testReturnInScrolledWrappedAndUnwrappedEditorsKeepsConfiguredCursorAndFont() async throws {
        let installed = EditorFontChoice.choices.dropFirst(2)
        let first = installed.first ?? .jetBrainsMono
        let second = installed.dropFirst().first ?? .sourceCodePro
        let cases:[(CursorShape,CursorBlinkRate,EditorFontChoice,Bool,NSAppearance.Name)] = [
            (.line,.off,.jetBrainsMono,true,.aqua),(.block,.fast,.sourceCodePro,true,.darkAqua),
            (.block,.off,first,false,.aqua),(.line,.fast,second,false,.darkAqua),
            (.underline,.off,.jetBrainsMono,true,.aqua),(.underline,.fast,.sourceCodePro,false,.darkAqua),
            (.underline,.normal,first,true,.aqua),(.underline,.slow,EditorFontChoice.matching("CourierNewPSMT") ?? second,false,.darkAqua)]
        for (index,variant) in cases.enumerated() {
            let (shape,blink,font,wrap,appearance)=variant
            let source=String(repeating:"A long synthetic line with Unicode 🌍 and words that wrap in a narrow viewport.\n",count:80)+"\nFinal synthetic line"
            let (model,container,window,coordinator,text,id)=try await cursorFixture(source:source,width:560,height:260,configuration:.init(fontSize:17,fontChoice:font,wrap:wrap,cursorShape:shape,cursorBlinkRate:blink), waitForInitialHighlight:false)
            window.orderFront(nil)
            window.appearance=NSAppearance(named:appearance)
            text.setSelectedRange(.init(location:text.string.utf16.count,length:0));text.scrollRangeToVisible(text.selectedRange());text.updateInsertionPointStateAndRestartTimer(true)
            let cursor=try XCTUnwrap(text.subviews.first{$0 is EditorCursorView})
            XCTAssertGreaterThan(text.enclosingScrollView?.contentView.bounds.minY ?? 0,0)
            for press in 0..<2 {
                let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
                text.keyDown(with: event)
                coordinator.render(try XCTUnwrap(model.current),in:container,configuration:.init(fontSize:17,fontChoice:font,wrap:wrap,cursorShape:shape,cursorBlinkRate:blink))
                await coordinator.pending[id]?.value
                let layout = try XCTUnwrap(text.layoutManager)
                // A trailing newline puts the insertion point in AppKit's extra line fragment.
                let line = layout.extraLineFragmentRect.offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
                let expectedY = shape == .underline ? line.maxY - 2 : line.minY
                let context = "\(font.title), \(shape), wrap=\(wrap), Return \(press + 1)"
                XCTAssertGreaterThan(line.height, 0, context)
                XCTAssertEqual(cursor.frame.minY, expectedY, accuracy: 0.5, context)
                XCTAssertTrue(text.visibleRect.contains(cursor.frame), context)
                XCTAssertEqual(text.selectedRange(),NSRange(location:text.string.utf16.count,length:0))
            }
            XCTAssertEqual(text.string,source+"\n\n");XCTAssertEqual(model.current?.text,text.string)
            XCTAssertEqual(text.cursorShape,shape);XCTAssertEqual(text.cursorBlinkRate,blink)
            XCTAssertEqual(text.font?.fontName,EditorFont.font(size:17,choice:font).fontName)
            if shape == .line {XCTAssertEqual(cursor.frame.width,2,accuracy:0.01)}else{XCTAssertGreaterThan(cursor.frame.width,2)}
            if let output=ProcessInfo.processInfo.environment["PLAINTHINGS_VERIFICATION_OUTPUT"] {
                text.updateInsertionPointStateAndRestartTimer(true)
                if let bitmap=container.bitmapImageRepForCachingDisplay(in:container.bounds) {
                    container.cacheDisplay(in:container.bounds,to:bitmap)
                    try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:output).appendingPathComponent("cursor-return-case-\(index).png"))
                }
            }
            XCTAssertEqual(model.selectedID,id);_ = await model.flush();window.contentView=nil
        }
    }
    func testReturnHighlightUndoAndRedoKeepCaretOnActualInsertionLine() async throws {
        let source="Unicode 🌍 source\nLast line"
        let (model,container,window,coordinator,text,_)=try await cursorFixture(source:source,width:600,height:320,configuration:.init(cursorShape:.block,cursorBlinkRate:.off))
        let cursor=try XCTUnwrap(text.subviews.first{$0 is EditorCursorView}),startY=cursor.frame.minY,height=cursor.frame.height
        text.breakUndoCoalescing();text.insertNewline(nil);text.breakUndoCoalescing()
        coordinator.render(try XCTUnwrap(model.current),in:container,configuration:.init(cursorShape:.block,cursorBlinkRate:.off));try await Task.sleep(for:.milliseconds(200))
        XCTAssertEqual(text.string,source+"\n");XCTAssertEqual(cursor.frame.minY,startY+height,accuracy:0.5)
        text.undoManager?.undo();try await Task.sleep(for:.milliseconds(200))
        XCTAssertEqual(text.string,source);XCTAssertEqual(model.current?.text,source);XCTAssertEqual(cursor.frame.minY,startY,accuracy:0.5)
        XCTAssertEqual(text.selectedRange(),NSRange(location:source.utf16.count,length:0))
        text.undoManager?.redo();try await Task.sleep(for:.milliseconds(200))
        XCTAssertEqual(text.string,source+"\n");XCTAssertEqual(model.current?.text,text.string);XCTAssertEqual(cursor.frame.minY,startY+height,accuracy:0.5)
        XCTAssertEqual(text.selectedRange(),NSRange(location:text.string.utf16.count,length:0))
        _ = await model.flush();window.contentView=nil
    }
    private func cursorFixture(source:String,width:Double,height:Double,configuration:EditorConfiguration,waitForInitialHighlight:Bool = true) async throws -> (AppModel,NSView,NSWindow,NativeEditor.Coordinator,PlainTextView,UUID) {
        _ = NSApplication.shared
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsCursorFixture-\(UUID())"),suite="PlainThingsCursorFixture.\(UUID())"
        let defaults=UserDefaults(suiteName:suite)!,model=AppModel(root:root,defaults:defaults);await model.load()
        addTeardownBlock{try? FileManager.default.removeItem(at:root);UserDefaults(suiteName:suite)?.removePersistentDomain(forName:suite)}
        let id=try XCTUnwrap(model.selectedID);model.textChanged(id,text:source)
        let container=NSView(frame:NSRect(x:0,y:0,width:width,height:height)),window=ReturnKeyWindow(contentRect:container.frame,styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false;window.contentView=container
        let coordinator=NativeEditor.Coordinator(model:model);coordinator.render(try XCTUnwrap(model.current),in:container,configuration:configuration)
        container.layoutSubtreeIfNeeded()
        if waitForInitialHighlight {
            await coordinator.pending[id]?.value
        } else {
            // Let the editor mount, then type while its deferred first highlight is pending.
            await Task.yield()
        }
        let text=try XCTUnwrap(model.editorSessions.scrollViews[id]?.documentView as? PlainTextView)
        XCTAssertTrue(window.makeFirstResponder(text));text.setSelectedRange(.init(location:text.string.utf16.count,length:0));text.updateInsertionPointStateAndRestartTimer(true)
        text.undoManager?.removeAllActions()
        return(model,container,window,coordinator,text,id)
    }
}
