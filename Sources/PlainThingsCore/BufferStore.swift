import CryptoKit
import Darwin
import Foundation

public struct LibraryLoad: Sendable {
    public var buffers: [NoteBuffer]
    public var notices: [String]
}
public enum BufferWriteStage: Sendable {
    case previousCopy, currentCopy, clearHistoryCopies, deletionCleanup, restorationCleanup
}
public struct BufferRestoration: Sendable {
    public var buffer: NoteBuffer
    public var notices: [String]
}

public actor BufferStore {
    public nonisolated let root: URL
    private var plainInspected = false
    private var requiresHeader = false
    private var recoveryNotices = [String]()
    public func beginWriting() throws { try acquireLease() }
    private func privateDirectory(_ url: URL) throws {
        try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw PlainError("Library links are unsupported.")
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
    private var protection: LibraryProtection?
    private var libraryKey: SymmetricKey? { didSet { if libraryKey == nil { timeline = nil } } }
    // Only the most recently opened timeline is kept. Never retain decrypted bodies.
    private var timeline: (id: UUID, tip: String, records: [UUID: SavedVersion])?
    private var lease: Int32 = -1
    private var committed: [UUID: Int] = [:]
    private var tombstones: Set<UUID> = []
    private let files = FileManager.default
    private let failureInjector: (@Sendable (BufferWriteStage, UUID) throws -> Void)?
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    public init(root: URL, failureInjector: (@Sendable (BufferWriteStage, UUID) throws -> Void)? = nil) {
        self.root = root
        self.failureInjector = failureInjector
    }
    private var live: URL { root.appendingPathComponent("Buffers", isDirectory: true) }
    private var trash: URL { root.appendingPathComponent("Recently Deleted", isDirectory: true) }
    private var recovery: URL { root.appendingPathComponent("Recovery", isDirectory: true) }
    private func prepare() throws {
        for directory in [live, trash, recovery] { try privateDirectory(directory) }
    }
    private func url(_ id: UUID) -> URL { live.appendingPathComponent(id.uuidString).appendingPathExtension("json") }
    private struct CheckedNote: Decodable {
        let value: NoteBuffer
        enum Keys: String, CodingKey { case schemaVersion }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            guard (1...8).contains(try fields.decode(Int.self, forKey: .schemaVersion)) else {
                throw PlainError("Unsupported document version. It was preserved.")
            }
            var note = try NoteBuffer(from: decoder)
            let stored = note.blockBreaks
            note.setBlockBreaks(stored)
            guard note.blockBreaks == stored else { throw PlainError("Invalid buffer block boundaries.") }
            value = note
        }
    }
    private func read(_ url: URL) throws -> NoteBuffer {
        let data = try readBytes(url)
        return try JSONDecoder().decode(CheckedNote.self, from: data).value
    }
    public func load() throws -> LibraryLoad { try load(authenticated: [:]) }

    private func load(authenticated: [URL: Data]) throws -> LibraryLoad {
        try checkAccess()
        try prepare()
        committed = [:]
        let deletedFiles = try files.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "json"
        }
        var deletionRevisions: [UUID: Int] = [:]
        for file in deletedFiles {
            if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) {
                deletionRevisions[id] = (try? read(file).revision) ?? Int.max
            }
        }
        tombstones = Set(deletionRevisions.keys)
        let entries = try files.contentsOfDirectory(at: live, includingPropertiesForKeys: nil)
        let names = Set(
            entries.compactMap { item -> String? in
                if item.lastPathComponent.hasSuffix(".json.previous") {
                    return String(item.lastPathComponent.dropLast(9))
                }
                return item.pathExtension == "json" ? item.lastPathComponent : nil
            })
        var buffers: [NoteBuffer] = []
        var notices = recoveryNotices
        recoveryNotices = []
        for name in names.sorted() {
            let current = live.appendingPathComponent(name)
            do {
                let buffer: NoteBuffer
                if let data = authenticated[current] {
                    buffer = try JSONDecoder().decode(CheckedNote.self, from: data).value
                } else {
                    buffer = try read(current)
                }
                guard current.deletingPathExtension().lastPathComponent == buffer.id.uuidString else {
                    throw PlainError("Document identity mismatch: \(name). It was preserved.")
                }
                if let removed = deletionRevisions[buffer.id], removed >= buffer.revision { continue }
                tombstones.remove(buffer.id)
                buffers.append(buffer)
                committed[buffer.id] = buffer.revision
            } catch {
                // A future schema must never be replaced by an older recovery document.
                if let data = try? readBytes(current),
                    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let version = object["schemaVersion"] as? Int, !(1...8).contains(version)
                {
                    notices.append("\(name) uses version \(version) and was preserved without changes.")
                    continue
                }
                let previous = current.appendingPathExtension("previous")
                do {
                    let recovered = try read(previous)
                    try acquireLease()
                    guard recovered.id.uuidString == current.deletingPathExtension().lastPathComponent else {
                        throw error
                    }
                    if let removed = deletionRevisions[recovered.id], removed >= recovered.revision { continue }
                    if files.fileExists(atPath: current.path) {
                        let evidence = recovery.appendingPathComponent(
                            "\(recovered.id.uuidString)-\(UUID().uuidString).damaged")
                        try writeBytes(Data(contentsOf: current), to: evidence)
                    }
                    try writeBytes(encoder.encode(recovered), to: current)
                    buffers.append(recovered)
                    committed[recovered.id] = recovered.revision
                    tombstones.remove(recovered.id)
                    notices.append("Recovered \(recovered.title) from its previous saved copy.")
                } catch {
                    notices.append("Could not open \(name). Its files were preserved. \(error.localizedDescription)")
                }
            }
        }
        for index in buffers.indices {
            let id = buffers[index].id
            guard files.fileExists(atPath: clearMarker(id).path) else { continue }
            try acquireLease()
            let target = try JSONDecoder().decode(Int.self, from: readBytes(clearMarker(id)))
            if buffers[index].revision < target && !buffers[index].messages.isEmpty {
                buffers[index].messages = []
                buffers[index].touch()
            }
            try clearHistory(buffers[index])
        }
        return LibraryLoad(buffers: buffers.sorted { $0.created < $1.created }, notices: notices)
    }
    @discardableResult public func save(_ buffer: NoteBuffer) throws -> Bool {
        try acquireLease()
        try checkAccess()
        try prepare()
        guard !tombstones.contains(buffer.id) else { return false }
        guard buffer.revision >= (committed[buffer.id] ?? -1) else { return false }
        let destination = url(buffer.id)
        if files.fileExists(atPath: destination.path) {
            if committed[buffer.id] == nil, try read(destination).revision > buffer.revision { return false }
            let old = try readBytes(destination)
            try failureInjector?(.previousCopy, buffer.id)
            try writeBytes(old, to: destination.appendingPathExtension("previous"))
        }
        try failureInjector?(.currentCopy, buffer.id)
        try writeBytes(encoder.encode(buffer), to: destination)
        committed[buffer.id] = buffer.revision
        return true
    }
    public func applyGistPull(_ review: GistPullReview) throws -> NoteBuffer {
        try checkAccess()
        try Task.checkCancellation()
        guard review.canApply else { throw PlainError("Local edits conflict with the Gist. No text was replaced.") }
        guard !tombstones.contains(review.source.id), try read(url(review.source.id)) == review.source else {
            throw PlainError("The saved buffer changed. Check for Gist changes again.")
        }
        let verified = try GistPullReview(source: review.source, remote: review.remote)
        guard verified.canApply, try archive().settings().enabled else {
            throw PlainError("Enable encrypted version history in Storage before pulling into this buffer.")
        }
        guard try checkpoint(review.source, label: "Before Gist Pull", reason: .saved) != nil else {
            throw PlainError("The safety version could not be saved. The buffer was not replaced.")
        }
        try Task.checkCancellation()
        let updated = try verified.updatedBuffer()
        guard try save(updated) else { throw PlainError("Stale Gist pull.") }
        return updated
    }
    private func clearMarker(_ id: UUID) -> URL { root.appendingPathComponent(".clear-" + id.uuidString) }
    public func clearHistory(_ buffer: NoteBuffer) throws {
        try acquireLease()
        try checkAccess()
        guard !tombstones.contains(buffer.id), buffer.revision >= (committed[buffer.id] ?? -1) else {
            throw PlainError("Stale history clear.")
        }
        try writeBytes(encoder.encode(buffer.revision), to: clearMarker(buffer.id))
        guard try save(buffer) else { throw PlainError("Stale history clear.") }
        try failureInjector?(.clearHistoryCopies, buffer.id)
        // Remove retained transcripts too; the new clean document becomes its own recovery copy.
        try writeBytes(encoder.encode(buffer), to: url(buffer.id).appendingPathExtension("previous"))
        for item in try files.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
        where item.lastPathComponent.hasPrefix(buffer.id.uuidString) { try files.removeItem(at: item) }
        let staleDeleted = trash.appendingPathComponent(buffer.id.uuidString).appendingPathExtension("json")
        if files.fileExists(atPath: staleDeleted.path) { try files.removeItem(at: staleDeleted) }
        try files.removeItem(at: clearMarker(buffer.id))
    }
    @discardableResult public func delete(_ buffer: NoteBuffer) throws -> [String] {
        try acquireLease()
        try checkAccess()
        try prepare()
        let destination = trash.appendingPathComponent(buffer.id.uuidString).appendingPathExtension("json")
        guard !tombstones.contains(buffer.id), !files.fileExists(atPath: clearMarker(buffer.id).path) else {
            throw PlainError("Resolve pending changes before deleting.")
        }
        if files.fileExists(atPath: url(buffer.id).path), try read(url(buffer.id)).revision > buffer.revision {
            throw PlainError("The saved buffer changed. Refresh before deleting.")
        }
        var removed = buffer
        removed.touch()
        // The atomic Trash document commits deletion before best-effort cleanup.
        // On restart its revision prevents a leftover live copy from resurrecting.
        try writeBytes(encoder.encode(removed), to: destination)
        committed.removeValue(forKey: buffer.id)
        tombstones.insert(buffer.id)
        do {
            try failureInjector?(.deletionCleanup, buffer.id)
            for item in [url(buffer.id), url(buffer.id).appendingPathExtension("previous")]
            where files.fileExists(atPath: item.path) { try files.removeItem(at: item) }
            return []
        } catch {
            return [
                "The buffer is safely in Recently Deleted, but an old disk copy could not be cleaned up: \(error.localizedDescription)"
            ]
        }
    }
    public func deleted() throws -> [NoteBuffer] {
        try checkAccess()
        try prepare()
        return try files.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { try read($0) }.filter { removed in
                guard let active = try? read(url(removed.id)) else { return true }
                return active.revision <= removed.revision
            }.sorted { $0.modified > $1.modified }
    }
    @discardableResult public func restore(_ buffer: NoteBuffer) throws -> BufferRestoration {
        try verifyTrash(buffer)
        var restored = buffer
        restored.touch()
        tombstones.remove(buffer.id)
        do { guard try save(restored) else { throw PlainError("Stale restoration.") } } catch {
            tombstones.insert(buffer.id)
            throw error
        }
        // The newer live revision commits restoration even if Trash cleanup fails.
        do {
            try failureInjector?(.restorationCleanup, buffer.id)
            try files.removeItem(at: trash.appendingPathComponent(buffer.id.uuidString).appendingPathExtension("json"))
            return BufferRestoration(buffer: restored, notices: [])
        } catch {
            return BufferRestoration(
                buffer: restored,
                notices: [
                    "The buffer was restored, but its obsolete Trash copy could not be cleaned up: \(error.localizedDescription)"
                ])
        }
    }
    private func verifyTrash(_ buffer: NoteBuffer) throws {
        try acquireLease()
        try checkAccess()
        let path = trash.appendingPathComponent(buffer.id.uuidString + ".json")
        let stored = try read(path)
        guard stored == buffer, stored.text.utf8.elementsEqual(buffer.text.utf8),
            stored.title.utf8.elementsEqual(buffer.title.utf8)
        else { throw PlainError("Recently Deleted changed. Refresh and try again.") }
        if files.fileExists(atPath: url(buffer.id).path), try read(url(buffer.id)).revision > buffer.revision {
            throw PlainError("This buffer has already been restored.")
        }
    }
    public func permanentlyDelete(_ buffer: NoteBuffer, includingVersions: Bool = false) throws {
        try verifyTrash(buffer)
        try failureInjector?(.deletionCleanup, buffer.id)
        for item in [url(buffer.id), url(buffer.id).appendingPathExtension("previous")]
        where files.fileExists(atPath: item.path) { try files.removeItem(at: item) }
        for item in try files.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil)
        where item.lastPathComponent.hasPrefix(buffer.id.uuidString) { try files.removeItem(at: item) }
        // Trash remains the retry record until all requested cleanup succeeds.
        if includingVersions && hasVersionArchive() { try deleteVersions(buffer.id) }
        try files.removeItem(at: trash.appendingPathComponent(buffer.id.uuidString).appendingPathExtension("json"))
    }

    deinit {
        if lease >= 0 {
            flock(lease, LOCK_UN)
            close(lease)
        }
    }
    private var protectionURL: URL { root.appendingPathComponent("LibraryProtection.json") }
    private func relative(_ url: URL) throws -> String {
        let prefix = root.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { throw PlainError("Invalid library file location.") }
        return String(path.dropFirst(prefix.count))
    }
    private func acquireLease() throws {
        guard lease < 0 else { return }
        try privateDirectory(root)
        let descriptor = Darwin.open(
            root.appendingPathComponent(".library-protection.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW,
            S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw PlainError("Could not protect library access.") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw PlainError("This library is already open in another Plain Things instance. Quit that instance first.")
        }
        lease = descriptor
    }
    public func protectionStatus() throws -> LibraryProtection? {
        guard files.fileExists(atPath: protectionURL.path) else {
            guard !requiresHeader, libraryKey == nil, !hasVersionArchive() else {
                throw PlainError("Protection settings missing. Restore the header or use recovery.")
            }
            if files.fileExists(atPath: protectionURL.appendingPathExtension("previous").path) {
                throw PlainError(
                    "The protection header is missing. Use your recovery key with the retained header backup.")
            }
            if !plainInspected {
                for url in try managedFiles(tolerateVanished: true) {
                    do {
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        if LibraryCipher.isEncrypted(try handle.read(upToCount: 8) ?? Data()) {
                            throw PlainError(
                                "Encrypted files exist without their protection header. Restore the header from backup."
                            )
                        }
                    } catch { if !isMissingFile(error) { throw error } }
                }
            }
            plainInspected = true
            protection = nil
            return nil
        }
        try acquireLease()
        do {
            let value = try JSONDecoder().decode(LibraryProtection.self, from: Data(contentsOf: protectionURL))
            guard (1...3).contains(value.version) else { throw PlainError("Unsupported protection version.") }
            requiresHeader = true
            protection = value
            return value
        } catch {
            throw PlainError(
                "Library protection settings could not be read. Use your recovery key; existing files were preserved.")
        }
    }
    public func recoveryCandidate(_ recovery: LibraryRecoveryKey) throws -> LibraryProtection {
        try acquireLease()
        let primary = try? recoveryProtection()
        if let primary, (try? recovery.unwrap(primary)) != nil { return primary }
        let backup = try JSONDecoder().decode(
            LibraryProtection.self, from: Data(contentsOf: protectionURL.appendingPathExtension("previous")))
        guard (1...3).contains(backup.version), primary == nil || primary?.libraryID == backup.libraryID,
            !hasVersionArchive() || backup.version >= 2
        else { throw PlainError("Backup identity mismatch.") }
        _ = try recovery.unwrap(backup)
        return backup
    }
    public func recoveryProtection() throws -> LibraryProtection {
        if let current = try? protectionStatus() { return current }
        let previous = protectionURL.appendingPathExtension("previous")
        guard let candidate = try? JSONDecoder().decode(LibraryProtection.self, from: Data(contentsOf: previous)),
            (1...3).contains(candidate.version)
        else {
            throw PlainError(
                "No usable protection header is available. Restore LibraryProtection.json with the encrypted library from backup."
            )
        }
        return candidate
    }
    private func storeProtection(_ value: LibraryProtection, key: SymmetricKey) throws {
        var verified = value
        try verified.authenticate(with: key)
        if let current = try? Data(contentsOf: protectionURL),
            let prior = try? JSONDecoder().decode(LibraryProtection.self, from: current),
            (try? prior.validate(with: key)) != nil
        {
            try PrivateFiles.write(current, to: protectionURL.appendingPathExtension("previous"))
        }
        try PrivateFiles.write(encoder.encode(verified), to: protectionURL)
        requiresHeader = true
        plainInspected = false
        protection = verified
    }
    private func checkAccess() throws {
        if requiresHeader && protection == nil { throw PlainError("Library remains protected.") }
        if protection == nil && (!plainInspected || files.fileExists(atPath: protectionURL.path)) {
            _ = try protectionStatus()
        }
        if let protection {
            guard files.fileExists(atPath: protectionURL.path) else {
                throw PlainError("The protection header is missing. Existing protected files were preserved.")
            }
            guard libraryKey != nil else { throw PlainError("Unlock the protected library first.") }
            guard protection.mode == .encrypted else {
                throw PlainError("Finish the interrupted encryption change before editing buffers.")
            }
        }
    }
    private func readBytes(_ url: URL) throws -> Data {
        try checkAccess()
        let data = try Data(contentsOf: url)
        if let protection, let libraryKey {
            return try LibraryCipher.open(data, key: libraryKey, libraryID: protection.libraryID, path: relative(url))
        }
        guard !LibraryCipher.isEncrypted(data) else {
            throw PlainError(
                "Encrypted buffers were found without their protection header. Restore the header from backup; files were preserved."
            )
        }
        return data
    }
    private func writeBytes(_ data: Data, to url: URL) throws {
        try checkAccess()
        let output: Data
        if let protection, let libraryKey {
            output = try LibraryCipher.seal(data, key: libraryKey, libraryID: protection.libraryID, path: relative(url))
        } else {
            output = data
        }
        try PrivateFiles.write(output, to: url)
    }
    public func unlock(key: SymmetricKey) throws {
        _ = try unlock(key: key, reuseLimit: 0)
    }
    // No suspension or cross-call cache between validating the ciphertext and decoding the notes.
    public func unlockAndLoad(key: SymmetricKey) throws -> LibraryLoad {
        do { return try load(authenticated: unlock(key: key, reuseLimit: 32 * 1024 * 1024)) } catch {
            lock()
            throw error
        }
    }
    private func unlock(key: SymmetricKey, reuseLimit: Int) throws -> [URL: Data] {
        guard let current = try protectionStatus() else { throw PlainError("No encrypted library is configured.") }
        try current.validate(with: key)
        libraryKey = key
        do {
            if current.mode != .encrypted { try resumeConversion() }
            // Reject unexpected plaintext before exposing any protected buffer.
            if let protection {
                return try inspectProtected(protection, key: key, reuseLimit: reuseLimit)
            }
            return [:]
        } catch {
            libraryKey = nil
            throw error
        }
    }
    @discardableResult private func inspectProtected(
        _ header: LibraryProtection, key: SymmetricKey, reuseLimit: Int = 0
    ) throws -> [URL: Data] {
        var remaining = reuseLimit
        var reusable: [URL: Data] = [:]
        recoveryNotices = []
        for url in try managedFiles() {
            let raw = try Data(contentsOf: url)
            guard LibraryCipher.isEncrypted(raw) else {
                throw PlainError("Unexpected plaintext in protected storage. Move unrelated files outside the library.")
            }
            do {
                let bytes = try LibraryCipher.open(raw, key: key, libraryID: header.libraryID, path: relative(url))
                if remaining >= bytes.count, url.pathExtension == "json",
                    url.deletingLastPathComponent().standardizedFileURL.path == live.standardizedFileURL.path
                {
                    reusable[url] = bytes
                    remaining -= bytes.count
                }
            } catch {
                if url.pathExtension == "previous" {
                    let evidence = recovery.appendingPathComponent(
                        url.deletingPathExtension().deletingPathExtension().lastPathComponent + "-" + UUID().uuidString
                            + ".damaged")
                    try PrivateFiles.write(
                        LibraryCipher.seal(raw, key: key, libraryID: header.libraryID, path: relative(evidence)),
                        to: evidence)
                    try files.removeItem(at: url)
                }
                recoveryNotices.append("A damaged encrypted file was preserved: " + url.lastPathComponent)
            }
        }
        return reusable
    }
    public func lock() {
        libraryKey = nil
        committed = [:]
        tombstones = []
    }
    public func closeProtectedLibrary() {
        lock()
        if lease >= 0 {
            flock(lease, LOCK_UN)
            close(lease)
            lease = -1
        }
    }
    var hasActiveKey: Bool { libraryKey != nil }
    public func sealSession(_ data: Data) throws -> Data {
        guard let protection, let libraryKey else { throw PlainError("No unlocked encrypted library is available.") }
        return try LibraryCipher.seal(data, key: libraryKey, libraryID: protection.libraryID, path: ".locked-session")
    }
    public func openSession(_ data: Data) throws -> Data {
        guard let protection, let libraryKey else { throw PlainError("Unlock the library first.") }
        return try LibraryCipher.open(data, key: libraryKey, libraryID: protection.libraryID, path: ".locked-session")
    }
    private func isMissingFile(_ error: any Error) -> Bool {
        let value = error as NSError
        if value.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(value.code)
        {
            return true
        }
        if value.domain == NSPOSIXErrorDomain && value.code == Int(ENOENT) { return true }
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError { return isMissingFile(underlying) }
        return false
    }
    private func managedFiles(tolerateVanished: Bool = false) throws -> [URL] {
        var result: [URL] = []
        func visit(_ item: URL) throws {
            do {
                let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
                guard values.isSymbolicLink != true else {
                    throw PlainError("A library item is a symbolic link. Inspection was stopped.")
                }
                if values.isDirectory == true {
                    // Recursive throwing enumeration must not silently skip unreadable subdirectories.
                    for child in try files.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                        try visit(child)
                    }
                } else if values.isRegularFile == true {
                    result.append(item)
                } else {
                    throw PlainError("An unsupported library item was preserved. Inspection was stopped.")
                }
            } catch { if !(tolerateVanished && isMissingFile(error)) { throw error } }
        }
        for directory in [live, trash, recovery] where files.fileExists(atPath: directory.path) { try visit(directory) }
        return result.sorted { $0.path < $1.path }
    }
    private var historyRoot: URL {
        root.resolvingSymlinksInPath().appendingPathComponent("VersionHistory.git", isDirectory: true)
    }
    private func archive() throws -> VersionArchive {
        try checkAccess()
        guard let protection, let libraryKey else {
            throw PlainError("Enable encryption and unlock buffers to use version history.")
        }
        return VersionArchive(root: historyRoot, libraryID: protection.libraryID, libraryKey: libraryKey)
    }
    public func hasVersionArchive() -> Bool { files.fileExists(atPath: historyRoot.path) }
    public func versionHistoryState() throws -> VersionHistoryState {
        try checkAccess()
        if protection == nil { return .init(exists: files.fileExists(atPath: historyRoot.path)) }
        return try archive().state()
    }
    public func configureVersionHistory(_ settings: VersionHistorySettings) throws {
        timeline = nil

        let value = try archive()
        // A history-capable header prevents an older app from decrypting buffers and
        // deleting the only key while an encrypted archive still depends on it.
        if var header = protection, header.version < 2, let libraryKey {
            header.version = 2
            try storeProtection(header, key: libraryKey)
        }
        // Recovery fallback must carry the same compatibility gate, too.
        if let verified = protection, verified.version >= 2 {
            try PrivateFiles.write(encoder.encode(verified), to: protectionURL.appendingPathExtension("previous"))
        }
        try value.configure(settings)
    }
    @discardableResult public func checkpoint(
        _ note: NoteBuffer, label: String? = nil, reason: VersionReason = .automatic, now: Date = Date()
    ) throws -> SavedVersion? {
        let result = try archive().checkpoint(note, label: label, reason: reason, now: now)
        if result != nil { timeline = nil }
        return result
    }
    public func automaticCheckpoint(_ note: NoteBuffer, now: Date) throws -> Date? {
        let history = try archive()
        if let latest = try history.latest(note.id), now.timeIntervalSince(latest.date) < 60 {
            return latest.date.addingTimeInterval(60)
        }
        _ = try checkpoint(note, reason: .automatic, now: now)
        return nil
    }
    public func hasVersions(_ id: UUID) throws -> Bool {
        let history = try archive()
        guard history.exists else { return false }
        _ = try history.settings()
        return try history.latest(id) != nil
    }
    public func versionCatalog() throws -> [SavedVersion] { try archive().catalog() }
    public func versions(_ buffer: UUID) throws -> [SavedVersion] {
        let history = try archive()
        let records = try history.versions(buffer)
        if let tip = try history.git.tip(buffer) {
            var index: [UUID: SavedVersion] = [:]
            for record in records {
                guard index.updateValue(record, forKey: record.id) == nil else {
                    throw PlainError("Duplicate version identity.")
                }
            }
            timeline = (buffer, tip, index)
        } else {
            timeline = nil
        }
        return records
    }
    public func versionContent(_ version: SavedVersion) throws -> VersionContent {
        let history = try archive()
        _ = try history.settings()
        if let timeline, timeline.id == version.bufferID, timeline.records[version.id] == version,
            try history.git.tip(version.bufferID) == timeline.tip
        {
            return try history.readContent(version)
        }
        return try history.content(version)
    }
    public func retainVersions(now: Date = Date()) throws {
        timeline = nil
        try archive().retain(now: now)
    }
    public func deleteVersion(_ version: SavedVersion) throws {
        timeline = nil

        let value = try archive()
        guard try value.versions(version.bufferID).contains(version) else {
            throw PlainError("Saved version no longer exists. Refresh history.")
        }
        try value.retain(removeVersion: version.id)
    }
    public func deleteVersions(_ buffer: UUID) throws {
        timeline = nil
        let value = try archive()
        if value.exists { try value.retain(removeBuffer: buffer) }
    }
    public func deleteAllVersions() throws {
        timeline = nil
        let value = try archive()
        if value.exists { try value.removeAll() }
    }
    private func fileDigest(_ data: Data, key: SymmetricKey) -> String {
        HMAC<SHA256>.authenticationCode(for: data, using: key).hexString
    }
    private func hashes(for value: LibraryProtection, key: SymmetricKey, allowPlaintext: Bool = false) throws
        -> [String: String]
    {
        var result: [String: String] = [:]
        for url in try managedFiles() {
            let path = try relative(url)
            let data = try Data(contentsOf: url)
            guard allowPlaintext || LibraryCipher.isEncrypted(data) else {
                throw PlainError(
                    "Unexpected plaintext in a protected library was preserved. Restore the original file from backup.")
            }
            let plain =
                LibraryCipher.isEncrypted(data)
                ? try LibraryCipher.open(data, key: key, libraryID: value.libraryID, path: path) : data
            result[path] = fileDigest(plain, key: key)
        }
        return result
    }
    public func enableEncryption(_ value: LibraryProtection, key: SymmetricKey) throws {
        guard !files.fileExists(atPath: protectionURL.path) else {
            throw PlainError("Library protection already exists.")
        }
        try acquireLease()
        try prepare()
        var pending = value
        pending.mode = .encrypting
        pending.transitionHashes = try hashes(for: value, key: key, allowPlaintext: true)
        try storeProtection(pending, key: key)
        libraryKey = key
        try resumeConversion()
    }
    public func disableEncryption() throws {
        timeline = nil

        guard !files.fileExists(atPath: historyRoot.path) else {
            throw PlainError(
                "Delete the encrypted version archive in Storage before turning off buffer encryption. Pausing history keeps its encrypted archive and recovery dependency."
            )
        }
        guard var pending = protection, let libraryKey else { throw PlainError("Unlock the library first.") }
        pending.mode = .decrypting
        pending.transitionHashes = try hashes(for: pending, key: libraryKey)
        try storeProtection(pending, key: libraryKey)
        try resumeConversion()
    }
    private func rotationDirectory(_ id: UUID) -> URL {
        root.deletingLastPathComponent().appendingPathComponent(".pt-rotation-" + id.uuidString, isDirectory: true)
    }

    public func pendingRotationCopy() -> URL? {
        guard let protection else { return nil }
        let folder = rotationDirectory(protection.libraryID)
        return files.fileExists(atPath: folder.path) ? folder : nil
    }

    // Carry the one-time import backup across the directory swap without
    // opening its files. Verify the same inodes before removing the old tree.
    private func preserveImportBackup(_ source: URL, at target: URL, verify: Bool) throws {
        var original = stat(), destination = stat()
        guard lstat(source.path, &original) == 0 else { throw PlainError("Cannot inspect the import backup.") }
        switch original.st_mode & S_IFMT {
        case S_IFDIR:
            if !verify { try privateDirectory(target) }
            guard lstat(target.path, &destination) == 0, destination.st_mode & S_IFMT == S_IFDIR else {
                throw PlainError("Cannot verify the import backup directory.")
            }
            let names = try files.contentsOfDirectory(atPath: source.path)
            for name in names {
                try preserveImportBackup(source.appendingPathComponent(name), at: target.appendingPathComponent(name), verify: verify)
            }
            guard Set(try files.contentsOfDirectory(atPath: target.path)) == Set(names) else {
                throw PlainError("The import backup changed during rotation.")
            }
        case S_IFREG:
            if !verify { try files.linkItem(at: source, to: target) }
            guard lstat(target.path, &destination) == 0, original.st_dev == destination.st_dev,
                  original.st_ino == destination.st_ino else { throw PlainError("Cannot verify the import backup.") }
        default:
            throw PlainError("Unsupported link or special file in the import backup.")
        }
    }

    // Keep the active tree intact until every replacement has been read back.
    // The same lock inode must protect both names across the atomic directory swap.
    public func rotateKey(from original: LibraryProtection, to replacement: LibraryProtection,
                          key: SymmetricKey) throws -> URL? {
        try checkAccess()
        guard lease >= 0, let oldKey = libraryKey, protection == original,
              original.mode == .encrypted, oldKey != key,
              try JSONDecoder().decode(LibraryProtection.self, from: Data(contentsOf: protectionURL)) == original,
              replacement.libraryID == original.libraryID, replacement.version == original.version,
              replacement.mode == .encrypted, replacement.requiresAuthentication == original.requiresAuthentication,
              replacement.keyID != original.keyID, replacement.retiringKeyIDs == nil,
              !(original.retiringKeyIDs ?? []).contains(replacement.keyID)
        else { throw PlainError("Library protection changed. Reopen the library before rotating its key.") }
        try original.validate(with: oldKey)
        try replacement.validate(with: key)
        let stage = rotationDirectory(original.libraryID)
        guard pendingRotationCopy() == nil else {
            throw PlainError("A previous rotation left an encrypted copy at " + stage.path + ". Review it before rotating again.")
        }
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var committedSwap = false
        defer { if !committedSwap { try? files.removeItem(at: stage) } }
        let managed = [live, trash, recovery]
        let names = Set(managed.map(\.lastPathComponent) + [historyRoot.lastPathComponent,
            protectionURL.lastPathComponent, protectionURL.lastPathComponent + ".previous"])
        let children = try files.contentsOfDirectory(atPath: root.path)
        let backup = "Migration Backups"
        guard !children.contains(where: { $0.hasPrefix(".clear-") }) else {
            throw PlainError("Finish clearing conversation history before rotating the library key.")
        }
        for name in children where !names.contains(name) {
            let item = root.appendingPathComponent(name)
            if name == backup {
                try preserveImportBackup(item, at: stage.appendingPathComponent(name), verify: false)
                continue
            }
            let attributes = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
                throw PlainError("Unexpected folder or link in the library. Rotation stopped without changing the library.")
            }
            try files.linkItem(at: item, to: stage.appendingPathComponent(name))
        }
        var held = stat(), staged = stat()
        guard fstat(lease, &held) == 0,
              lstat(stage.appendingPathComponent(".library-protection.lock").path, &staged) == 0,
              held.st_dev == staged.st_dev, held.st_ino == staged.st_ino else {
            throw PlainError("Could not preserve exclusive library access.")
        }
        for folder in managed { try privateDirectory(stage.appendingPathComponent(folder.lastPathComponent)) }
        let sources = try managedFiles()
        for source in sources {
            try Task.checkCancellation()
            let path = try relative(source)
            let output = stage.appendingPathComponent(path)
            try privateDirectory(output.deletingLastPathComponent())
            let bytes = try LibraryCipher.open(Data(contentsOf: source), key: oldKey, libraryID: original.libraryID, path: path)
            try PrivateFiles.write(LibraryCipher.seal(bytes, key: key, libraryID: original.libraryID, path: path), to: output)
            guard try LibraryCipher.open(Data(contentsOf: output), key: key, libraryID: original.libraryID, path: path) == bytes
            else { throw PlainError("Rotated file verification failed.") }
        }
        if hasVersionArchive() {
            try archive().rotate(into: VersionArchive(root: stage.appendingPathComponent(historyRoot.lastPathComponent),
                                                      libraryID: original.libraryID, libraryKey: key))
        }
        for name in [protectionURL.lastPathComponent, protectionURL.lastPathComponent + ".previous"] {
            let output = stage.appendingPathComponent(name)
            try PrivateFiles.write(encoder.encode(replacement), to: output)
            let saved = try JSONDecoder().decode(LibraryProtection.self, from: Data(contentsOf: output))
            try saved.validate(with: key)
            guard saved == replacement else { throw PlainError("Rotated header verification failed.") }
        }
        try Task.checkCancellation()
        guard try managedFiles() == sources,
              Set(try files.contentsOfDirectory(atPath: root.path)) == Set(children),
              renamex_np(root.path, stage.path, UInt32(RENAME_SWAP)) == 0 else {
            throw PlainError("Could not switch libraries atomically. The original library is still active.")
        }
        committedSwap = true
        protection = replacement
        libraryKey = key
        timeline = nil
        // A cleanup failure after commit must never trigger removal of the new protector.
        do {
            if children.contains(backup) {
                try preserveImportBackup(stage.appendingPathComponent(backup), at: root.appendingPathComponent(backup), verify: true)
            }
            try files.removeItem(at: stage)
            return nil
        }
        catch { return stage }
    }

    public func finishRetirement() throws -> LibraryProtection {
        guard var current = protection, let libraryKey else { throw PlainError("Unlock first.") }
        try current.validate(with: libraryKey)
        current.retiringKeyIDs = nil
        try storeProtection(current, key: libraryKey)
        guard let final = protection else { throw PlainError("Missing protection.") }
        try PrivateFiles.write(encoder.encode(final), to: protectionURL.appendingPathExtension("previous"))
        return final
    }
    public func replaceProtection(_ value: LibraryProtection, key: SymmetricKey, recovering: Bool = false) throws {
        try acquireLease()
        try value.validate(with: key)
        if recovering && value.mode == .encrypted {
            if hasVersionArchive() {
                guard value.version >= 2 else { throw PlainError("Incompatible history header.") }
                _ = try VersionArchive(root: historyRoot, libraryID: value.libraryID, libraryKey: key).settings()
            }
            try inspectProtected(value, key: key)
            try storeProtection(value, key: key)
            libraryKey = key
        } else if recovering {
            var pending = value
            pending.mode = .encrypting
            pending.transitionHashes = try value.transitionHashes ?? hashes(for: value, key: key)
            _ = try verifiedTransitionFiles(pending, key: key)
            try storeProtection(pending, key: key)
            libraryKey = key
            try resumeConversion()
        } else {
            guard let current = protection, current.libraryID == value.libraryID, current.mode == .encrypted else {
                throw PlainError("Invalid protection change.")
            }
            try current.validate(with: key)
            try storeProtection(value, key: key)
            libraryKey = key
        }
    }
    private func verifiedTransitionFiles(_ pending: LibraryProtection, key: SymmetricKey) throws -> [URL] {
        guard let hashes = pending.transitionHashes else { throw PlainError("Conversion journal is missing.") }
        let urls = try managedFiles()
        let actual = try Set(urls.map { try relative($0) })
        guard actual == Set(hashes.keys) else {
            throw PlainError(
                "Library files changed during conversion. No files were discarded; restore the missing files or retry from backup."
            )
        }
        for url in urls {
            let path = try relative(url)
            let raw = try Data(contentsOf: url)
            let plain =
                LibraryCipher.isEncrypted(raw)
                ? try LibraryCipher.open(raw, key: key, libraryID: pending.libraryID, path: path) : raw
            guard fileDigest(plain, key: key) == hashes[path] else {
                throw PlainError("A file changed or was damaged during conversion. Its bytes were preserved.")
            }
        }
        return urls
    }
    public func resumeConversion() throws {
        guard var pending = protection, let key = libraryKey, let hashes = pending.transitionHashes else { return }
        try pending.validate(with: key)
        let urls = try verifiedTransitionFiles(pending, key: key)
        for url in urls {
            try Task.checkCancellation()
            let path = try relative(url)
            let raw = try Data(contentsOf: url)
            let plain =
                LibraryCipher.isEncrypted(raw)
                ? try LibraryCipher.open(raw, key: key, libraryID: pending.libraryID, path: path) : raw
            guard fileDigest(plain, key: key) == hashes[path] else {
                throw PlainError("A file changed or was damaged during conversion. Its bytes were preserved.")
            }
            let output: Data
            if pending.mode == .encrypting {
                output = try LibraryCipher.seal(plain, key: key, libraryID: pending.libraryID, path: path)
                guard try LibraryCipher.open(output, key: key, libraryID: pending.libraryID, path: path) == plain else {
                    throw PlainError("Encrypted conversion could not be verified.")
                }
            } else {
                output = plain
            }
            try failureInjector?(
                .currentCopy, UUID(uuidString: url.deletingPathExtension().lastPathComponent) ?? pending.libraryID)
            try PrivateFiles.write(output, to: url)
        }
        if pending.mode == .decrypting {
            let backup = protectionURL.appendingPathExtension("previous")
            if files.fileExists(atPath: backup.path) { try files.removeItem(at: backup) }
            try files.removeItem(at: protectionURL)
            requiresHeader = false
            plainInspected = false
            protection = nil
            libraryKey = nil
        } else {
            pending.mode = .encrypted
            pending.transitionHashes = nil
            try storeProtection(pending, key: key)
            // The durable backup must describe the completed state, not a stale conversion journal.
            if let protection {
                try PrivateFiles.write(encoder.encode(protection), to: protectionURL.appendingPathExtension("previous"))
            }
        }
    }
}

// Sync writes only through the normal local lease, encryption and recovery paths.
extension BufferStore {
    public func driveTrashIDs() throws -> Set<UUID> {
        try checkAccess()
        try prepare()
        return Set(try files.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) })
    }

    public func installDriveChange(_ change: DriveChange, replacing original: NoteBuffer?) throws -> NoteBuffer? {
        try Task.checkCancellation()
        try checkAccess()
        let id = change.id
        let liveURL = url(id)
        let trashURL = trash.appendingPathComponent(id.uuidString + ".json")
        let hasTrash = files.fileExists(atPath: trashURL.path)
        if let original {
            let stored = try read(liveURL)
            guard original.id == id, original == stored, VersionContent(stored) == VersionContent(original) else {
                throw PlainError("Local edits changed during sync. Retry after saving.")
            }
            if hasVersionArchive(), try archive().settings().enabled {
                guard try checkpoint(original, label: "Before iCloud Sync", reason: .saved) != nil else {
                    throw PlainError("Could not save the pre-sync version.")
                }
            }
            if change.content == nil {
                _ = try delete(original)
                return nil
            }
        } else if files.fileExists(atPath: liveURL.path) && !tombstones.contains(id) {
            throw PlainError("A local buffer already exists. Reopen the library before syncing.")
        }

        let removed = original == nil && hasTrash ? try read(trashURL) : nil
        if let removed { try verifyTrash(removed) }
        let updated = try change.updated(original ?? removed)
        let wasDeleted = tombstones.remove(id) != nil
        do {
            guard try save(updated) else { throw PlainError("A newer local revision prevented sync.") }
        } catch {
            if wasDeleted { tombstones.insert(id) }
            throw error
        }
        if removed != nil { try? files.removeItem(at: trashURL) }
        return updated
    }
}
