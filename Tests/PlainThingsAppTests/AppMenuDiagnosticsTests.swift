import XCTest
import AppKit
@testable import PlainThings

@MainActor final class AppMenuDiagnosticsTests: XCTestCase {
    func testDiagnosticRequiresExplicitFlagAndAbsoluteOutputPath() {
        XCTAssertNil(AppMenuDiagnostics.outputURL(arguments: ["app"], environment: ["PLAINTHINGS_MENU_DIAGNOSTICS_OUTPUT":"/tmp/menu.json"]))
        XCTAssertNil(AppMenuDiagnostics.outputURL(arguments: ["app","--diagnose-app-menu"], environment: [:]))
        XCTAssertNil(AppMenuDiagnostics.outputURL(arguments: ["app","--diagnose-app-menu"], environment: ["PLAINTHINGS_MENU_DIAGNOSTICS_OUTPUT":"relative.json"]))
        XCTAssertEqual(AppMenuDiagnostics.outputURL(arguments: ["app","--diagnose-app-menu"], environment: ["PLAINTHINGS_MENU_DIAGNOSTICS_OUTPUT":"/tmp/menu.json"])?.path,"/tmp/menu.json")
    }
    func testReportCapturesTransientRowAndGeometryWithoutOtherMenuContents() throws {
        _ = NSApplication.shared
        let center=NotificationCenter(),root=NSMenu(),application=NSMenu(),foreign=NSMenu()
        let parent=NSMenuItem();parent.submenu=application;root.addItem(parent)
        application.addItem(withTitle:"Quit Test App",action:nil,keyEquivalent:"q")
        let services=NSMenuItem(title:"Services",action:nil,keyEquivalent:"");services.submenu=NSMenu();services.submenu?.addItem(withTitle:"PRIVATE SUBMENU CONTENT",action:nil,keyEquivalent:"");application.insertItem(services,at:0)
        foreign.addItem(withTitle:"PRIVATE BUFFER TITLE",action:nil,keyEquivalent:"")
        let file=FileManager.default.temporaryDirectory.appendingPathComponent("MenuDiagnostic-\(UUID()).json")
        defer{try? FileManager.default.removeItem(at:file)}
        var height=222.0
        let recorder=AppMenuDiagnostics(output:file,center:center,mainMenu:{root},popups:{[.init(width:200,height:height)]},version:"fixture")
        center.post(name:NSMenu.didBeginTrackingNotification,object:foreign)
        recorder.capture("ignored");center.post(name:NSMenu.didEndTrackingNotification,object:foreign)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        center.post(name:NSMenu.didBeginTrackingNotification,object:root)
        application.addItem(NSMenuItem(title:"",action:nil,keyEquivalent:""));height=246
        recorder.capture("hover")
        center.post(name:NSMenu.didEndTrackingNotification,object:root)
        let data=try Data(contentsOf:file),report=try JSONDecoder().decode(AppMenuDiagnostics.Report.self,from:data)
        XCTAssertEqual(report.appVersion,"fixture");XCTAssertTrue(report.samples.contains{$0.items.last?.title == "" && $0.popups.first?.height==246})
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("PRIVATE"))
        XCTAssertEqual(application.items.last?.title,"") // Recording never edits the menu or forces a repair.
        withExtendedLifetime(recorder){}
    }
}
