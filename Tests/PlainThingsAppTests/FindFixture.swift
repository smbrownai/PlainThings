import AppKit
import ObjectiveC
import XCTest

// NSTextFinder obtains its board by name. Redirect only that factory call inside
// the test process so neither the test nor AppKit reads or restores user data.
extension NSPasteboard {
    fileprivate static let isolatedFind = NSPasteboard.withUniqueName().name.rawValue
    @objc fileprivate dynamic class func fixturePasteboard(_ name: String) -> NSPasteboard {
        if name == NSPasteboard.Name.find.rawValue { return fixturePasteboard(isolatedFind) }
        return fixturePasteboard(name)  // Original implementation after exchange.
    }
}

@MainActor enum FindFixture {
    private static let installed: Bool = {
        guard let factory = class_getClassMethod(NSPasteboard.self, NSSelectorFromString("pasteboardWithName:")),
            let replacement = class_getClassMethod(NSPasteboard.self, #selector(NSPasteboard.fixturePasteboard(_:)))
        else { return false }
        _ = NSPasteboard.isolatedFind
        method_exchangeImplementations(factory, replacement)
        return NSPasteboard(name: .find).name.rawValue == NSPasteboard.isolatedFind
    }()
    static func board() throws -> NSPasteboard {
        guard installed else {
            throw NSError(
                domain: "FindFixture", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Native Find pasteboard isolation unavailable"])
        }
        let board = NSPasteboard(name: .find)
        board.clearContents()
        return board
    }
}
