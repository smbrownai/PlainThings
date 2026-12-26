import CryptoKit
import Foundation

public struct VersionHistorySettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var retentionDays: Int
    public init(enabled: Bool = false, retentionDays: Int = 30) {
        self.enabled = enabled
        self.retentionDays = retentionDays
    }
}
public enum VersionReason: String, Codable, Sendable {
    case automatic, saved, initial, beforeAI, beforeRestore, beforeDelete
}
public struct SavedVersion: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var bufferID: UUID
    public var date: Date
    public var label: String?
    public var reason: VersionReason
    public var title: String
    public var contentObjectID: String
    public var isNamed: Bool { label != nil }
}
public struct VersionContent: Codable, Equatable, Sendable {
    public var title: String
    public var text: String
    public var hashtags: [String]?
    public var blockBreaks: [Int]?
    public var language: Language
    public static func == (a: Self, b: Self) -> Bool {
        a.title.utf8.elementsEqual(b.title.utf8) && a.text.utf8.elementsEqual(b.text.utf8) && a.language == b.language && a.blockBreaks == b.blockBreaks && a.hashtags == b.hashtags
    }
    public init(_ note: NoteBuffer) {
        title = note.title
        text = note.text
        hashtags = note.hashtags
        blockBreaks = note.blockBreaks
        language = note.language
    }
}
public struct VersionHistoryState: Sendable {
    public var exists: Bool
    public var settings: VersionHistorySettings
    public var bytes: Int64
    public init(exists: Bool = false, settings: VersionHistorySettings = .init(), bytes: Int64 = 0) {
        self.exists = exists
        self.settings = settings
        self.bytes = bytes
    }
}

// Accessed only inside BufferStore's actor and its protected-library lease. No retained key/cache.
struct VersionArchive {
    let git: HistoryGit
    let libraryID: UUID
    let key: SymmetricKey
    init(root: URL, libraryID: UUID, libraryKey: SymmetricKey) {
        git = HistoryGit(root: root)
        self.libraryID = libraryID
        key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: libraryKey, salt: Data(libraryID.uuidString.utf8),
            info: Data("PlainThings.encrypted-history.v1".utf8), outputByteCount: 32)
    }
    private let encode = JSONEncoder()
    private func seal<T: Encodable>(_ value: T, path: String) throws -> Data {
        let bytes = try encode.encode(value)
        guard bytes.count <= 64 * 1024 * 1024 else {
            throw PlainError("This version is too large to archive. Your ordinary buffer save is unaffected.")
        }
        return try LibraryCipher.seal(bytes, key: key, libraryID: libraryID, path: "version-history/" + path)
    }
    private func open<T: Decodable>(_ type: T.Type, _ bytes: Data, path: String) throws -> T {
        try JSONDecoder().decode(
            type, from: LibraryCipher.open(bytes, key: key, libraryID: libraryID, path: "version-history/" + path))
    }
    var exists: Bool { FileManager.default.fileExists(atPath: git.root.path) }
    func settings() throws -> VersionHistorySettings {
        guard exists else { return .init() }
        try git.validate()
        let file = try git.safe("settings.enc")
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw PlainError("Version-history settings are missing. Archive preserved; retry or restore its backup.")
        }
        let result = try open(VersionHistorySettings.self, Data(contentsOf: file), path: "settings")
        guard [7, 30, 90, 365].contains(result.retentionDays) else {
            throw PlainError("Unsupported version-retention setting.")
        }
        return result
    }
    func configure(_ value: VersionHistorySettings) throws {
        guard [7, 30, 90, 365].contains(value.retentionDays) else {
            throw PlainError("Choose a supported retention period.")
        }
        if exists { _ = try settings() } else { try git.initialize() }
        try git.write(seal(value, path: "settings"), path: "settings.enc")
    }
    func state() throws -> VersionHistoryState {
        .init(exists: exists, settings: try settings(), bytes: exists ? try git.size() : 0)
    }
    private func parse(_ commit: HistoryGit.Commit, buffer: UUID) throws -> SavedVersion {
        let entries = try git.entries(commit.tree)
        guard entries.count == 2, let name = entries.keys.first(where: { $0.hasSuffix(".enc") }),
            let id = UUID(uuidString: String(name.dropLast(4))), let oid = entries[name]
        else { throw PlainError("Invalid encrypted-version tree.") }
        let (type, bytes) = try git.read(oid)
        guard type == "blob" else { throw PlainError("Invalid encrypted version.") }
        let value = try open(SavedVersion.self, bytes, path: "\(buffer.uuidString)/\(id.uuidString)")
        guard value.id == id, value.bufferID == buffer, value.contentObjectID == entries["content"] else {
            throw PlainError("Version identity verification failed.")
        }
        return value
    }
    func latest(_ id: UUID) throws -> SavedVersion? {
        try git.tip(id).map { try parse(git.readCommit($0), buffer: id) }
    }
    func catalog() throws -> [SavedVersion] {
        guard exists else { return [] }
        _ = try settings()
        return try git.buffers().compactMap { id in try latest(id) }.sorted { $0.date > $1.date }
    }
    func versions(_ buffer: UUID) throws -> [SavedVersion] {
        guard exists else { return [] }
        _ = try settings()
        return try git.chain(buffer).map { try parse($0, buffer: buffer) }
    }
    func content(_ version: SavedVersion) throws -> VersionContent {
        // Re-resolve the committed identity: callers cannot submit an arbitrary ciphertext pointer.
        guard let real = try versions(version.bufferID).first(where: { $0.id == version.id }), real == version else {
            throw PlainError("This saved version is no longer available. Refresh history.")
        }
        return try readContent(real)
    }
    func readContent(_ version: SavedVersion) throws -> VersionContent {
        let (type, bytes) = try git.read(version.contentObjectID)
        guard type == "blob" else { throw PlainError("Invalid saved-version content.") }
        return try open(VersionContent.self, bytes, path: "content/\(version.bufferID.uuidString)")
    }
    // Git object IDs change with ciphertext. Preserve logical IDs and rebuild each
    // branch oldest first, including paused history and versions of deleted notes.
    func rotate(into target: VersionArchive) throws {
        let policy = try settings()
        try target.configure(policy)
        guard try target.settings() == policy else { throw PlainError("History settings verification failed.") }
        for buffer in try git.buffers() {
            var parent: String?
            var contents = [String: String]()
            var expected = [SavedVersion]()
            for var record in try versions(buffer).reversed() {
                try Task.checkCancellation()
                if let existing = contents[record.contentObjectID] {
                    record.contentObjectID = existing
                } else {
                    let body = try readContent(record)
                    let sealed = try target.seal(body, path: "content/\(buffer.uuidString)")
                    let oid = try target.git.object("blob", sealed)
                    contents[record.contentObjectID] = oid
                    record.contentObjectID = oid
                    guard try target.readContent(record) == body else {
                        throw PlainError("Saved version verification failed.")
                    }
                }
                let path = "\(buffer.uuidString)/\(record.id.uuidString)"
                let oid = try target.git.object("blob", target.seal(record, path: path))
                let tree = try target.git.tree(["content": record.contentObjectID, record.id.uuidString + ".enc": oid])
                parent = try target.git.commit(tree: tree, parent: parent, date: record.date)
                expected.append(record)
            }
            try target.git.advance(buffer, to: parent)
            guard try target.versions(buffer).elementsEqual(expected.reversed()) else {
                throw PlainError("Version history verification failed.")
            }
        }
    }

    @discardableResult func checkpoint(
        _ note: NoteBuffer, label: String? = nil, reason: VersionReason, now: Date = Date()
    ) throws -> SavedVersion? {
        guard try settings().enabled else { return nil }
        let tip = try git.tip(note.id)
        let previous = try tip.map { try parse(git.readCommit($0), buffer: note.id) }
        let current = VersionContent(note)
        let old = try previous.map { try readContent($0) }
        if reason == .automatic, let previous {
            if current == old || now.timeIntervalSince(previous.date) < 60 { return nil }
        }
        let contentOID: String
        if current == old, let previous {
            contentOID = previous.contentObjectID
        } else {
            contentOID = try git.object("blob", seal(current, path: "content/\(note.id.uuidString)"))
        }
        let name = label.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
        let version = SavedVersion(
            id: UUID(), bufferID: note.id, date: now, label: name.map { $0.isEmpty ? "Saved version" : $0 },
            reason: reason, title: note.title, contentObjectID: contentOID)
        let record = try git.object("blob", seal(version, path: "\(note.id.uuidString)/\(version.id.uuidString)"))
        let tree = try git.tree(["content": contentOID, version.id.uuidString + ".enc": record])
        let commit = try git.commit(tree: tree, parent: tip, date: now)
        // All objects are durable before the single atomic branch update.
        try git.advance(note.id, to: commit)
        return version
    }
    func retain(now: Date = Date(), removeBuffer: UUID? = nil, removeVersion: UUID? = nil) throws {
        let policy = try settings()
        let cutoff = now.addingTimeInterval(-Double(policy.retentionDays) * 86400)
        // Authenticate all retained/deleted metadata first; never discard on corruption.
        let all = try git.buffers().map { id in (id, try git.chain(id).map { ($0, try parse($0, buffer: id)) }) }
        // A missing/corrupt blob must abort even when it belongs to an expiring version.
        var verified = Set<String>()
        var replacements: [(UUID, String?)] = []
        for (id, entries) in all {
            for (_, record) in entries where verified.insert(record.contentObjectID).inserted {
                _ = try readContent(record)
            }
            let keep =
                id == removeBuffer
                ? []
                : entries.enumerated().filter { index, entry in
                    entry.1.id != removeVersion
                        && (removeBuffer != nil || removeVersion != nil || index == 0 || entry.1.isNamed
                            || entry.1.date >= cutoff)
                }.map(\.element)
            guard keep.count != entries.count else { continue }
            var parent: String?
            for (commit, record) in keep.reversed() {
                parent = try git.commit(tree: commit.tree, parent: parent, date: record.date)
            }
            // Verify the replacement graph before moving any live branch.
            var next = parent
            for (_, expected) in keep {
                guard let oid = next else { throw PlainError("Incomplete replacement history.") }
                let commit = try git.readCommit(oid)
                guard try parse(commit, buffer: id) == expected else {
                    throw PlainError("Replacement history mismatch.")
                }
                next = commit.parent
            }
            guard next == nil else { throw PlainError("Unexpected parent in replacement history.") }
            replacements.append((id, parent))
        }
        for (id, parent) in replacements {
            try git.advance(id, to: parent)
        }
        try git.prune()
    }
    func removeAll() throws {
        // Reject symbolic links throughout before recursive deletion; do not traverse outside archive.
        _ = try git.safe()
        _ = try git.size()
        try FileManager.default.removeItem(at: git.root)
    }
}
