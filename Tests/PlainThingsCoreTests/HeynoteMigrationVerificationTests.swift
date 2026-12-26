import XCTest
import CryptoKit
@testable import PlainThingsCore

@MainActor final class HeynoteMigrationVerificationTests: XCTestCase {
    func testMigratedLibraryThroughNativeBufferStoreOnIsolatedCopy() async throws {
        guard let reportPath = ProcessInfo.processInfo.environment["PLAINTHINGS_MIGRATION_REPORT"] else {
            throw XCTSkip("One-time migration verification; no user data read by ordinary tests")
        }
        let result = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: reportPath))) as! [String: Any]
        let manifestPath = try XCTUnwrap(result["manifest"] as? String)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: manifestPath))) as! [String: Any]
        XCTAssertEqual(manifest["status"] as? String, "complete")
        let original = URL(fileURLWithPath: try XCTUnwrap(manifest["destination"] as? String))
        let entries = try XCTUnwrap(manifest["entries"] as? [[String: Any]])
        let created = Set(try XCTUnwrap(manifest["created_ids"] as? [String]))
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("PlainThingsMigrationNative-\(UUID())")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copy) }
        for directory in ["Buffers", "Recently Deleted", "Recovery"] {
            let source = original.appendingPathComponent(directory)
            if FileManager.default.fileExists(atPath: source.path) {
                try FileManager.default.copyItem(at: source, to: copy.appendingPathComponent(directory))
            }
        }
        let loaded = try await BufferStore(root: copy).load()
        XCTAssertTrue(loaded.notices.isEmpty, "Native library loading reported a problem (note contents are not logged)")
        let before = try XCTUnwrap(manifest["existing_buffer_count"] as? Int)
        XCTAssertEqual(loaded.buffers.count, before + created.count)
        for entry in entries {
            let id = try XCTUnwrap(entry["id"] as? String)
            guard created.contains(id) else { continue }
            let note = try XCTUnwrap(loaded.buffers.first { $0.id.uuidString == id })
            let hash = SHA256.hash(data: Data(note.text.utf8)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(hash, entry["text_sha256"] as? String)
            XCTAssertTrue(note.title == entry["title"] as? String, "Imported title mismatch")
            XCTAssertEqual(note.language.rawValue, entry["language"] as? String)
            XCTAssertEqual(note.schemaVersion, 1); XCTAssertTrue(note.messages.isEmpty); XCTAssertNil(note.remote)
            XCTAssertLessThanOrEqual(note.created, note.modified)
        }
        print("Native migration verification: \(created.count) imported buffers; \(loaded.buffers.count) total buffers. Original library was not opened for repair/writing.")
    }
}
