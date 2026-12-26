import CZlib
import CryptoKit
import Foundation

// App-owned bare Git, deliberately limited to loose objects and one linear ref per buffer.
// Never executes Git, hooks, filters, credential helpers, or user configuration.
struct HistoryGit {
    let root: URL
    private let fm = FileManager.default
    static let config = "[core]\n\trepositoryformatversion = 0\n\tbare = true\n\tlogallrefupdates = false\n"
    static func validID(_ id: String) -> Bool { id.count == 40 && id.allSatisfy { "0123456789abcdef".contains($0) } }
    func safe(_ path: String = "") throws -> URL {
        // macOS legitimately aliases /var and /tmp. The library location is supplied
        // by BufferStore; reject links at the archive boundary and every child.
        var current = root
        for part in [""] + path.split(separator: "/").map(String.init) {
            guard part != "..", part != "." else { throw PlainError("Invalid history location.") }
            if !part.isEmpty { current.appendPathComponent(part) }
            if let v = try? current.resourceValues(forKeys: [.isSymbolicLinkKey]), v.isSymbolicLink == true {
                throw PlainError("Version history contains a symbolic link. Its files were preserved.")
            }
        }
        return current
    }
    func validate() throws {
        let configURL = try safe("config")
        guard try String(contentsOf: configURL, encoding: .utf8) == Self.config,
            !fm.fileExists(atPath: try safe("packed-refs").path),
            !fm.fileExists(atPath: try safe("objects/pack").path)
        else {
            throw PlainError(
                "This version archive was modified by another Git tool. Restore the app-managed archive from backup; no files were changed."
            )
        }
        let refs = try safe("refs")
        for item in try fm.contentsOfDirectory(atPath: refs.path) where item != "heads" {
            throw PlainError("Unexpected history reference: \(item). Archive preserved.")
        }
    }
    func initialize() throws {
        let base = try safe()
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for p in ["objects", "refs/heads"] {
            try fm.createDirectory(
                at: safe(p), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        if !fm.fileExists(atPath: try safe("config").path) { try write(Data(Self.config.utf8), path: "config") }
        if !fm.fileExists(atPath: try safe("HEAD").path) {
            try write(Data("ref: refs/heads/history\n".utf8), path: "HEAD")
        }
        try validate()
    }
    func write(_ data: Data, path: String) throws {
        let url = try safe(path)
        try fm.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try PrivateFiles.write(data, to: url)
    }
    func object(_ type: String, _ body: Data) throws -> String {
        let bytes = Data("\(type) \(body.count)\0".utf8) + body
        let oid = Insecure.SHA1.hash(data: bytes).hexString
        let path = "objects/\(oid.prefix(2))/\(oid.dropFirst(2))"
        if fm.fileExists(atPath: try safe(path).path) {
            _ = try read(oid)
            return oid
        }
        var size = compressBound(uLong(bytes.count))
        var compressed = Data(count: Int(size))
        let code = compressed.withUnsafeMutableBytes { out in
            bytes.withUnsafeBytes { input in
                compress2(
                    out.bindMemory(to: Bytef.self).baseAddress, &size, input.bindMemory(to: Bytef.self).baseAddress,
                    uLong(bytes.count),
                    type == "blob" && LibraryCipher.isEncrypted(body) ? Z_NO_COMPRESSION : Z_DEFAULT_COMPRESSION)
            }
        }
        guard code == Z_OK else { throw PlainError("Could not compress a version-history object.") }
        compressed.count = Int(size)
        try write(compressed, path: path)
        return oid
    }
    func read(_ oid: String) throws -> (String, Data) {
        guard Self.validID(oid) else { throw PlainError("Invalid history object identity.") }
        let handle = try FileHandle(forReadingFrom: safe("objects/\(oid.prefix(2))/\(oid.dropFirst(2))"))
        defer { try? handle.close() }
        let source = try handle.boundedRead(limit: 80 * 1024 * 1024)
        var capacity = max(1024, source.count * 2)
        while capacity <= 160 * 1024 * 1024 {
            var result = Data(count: capacity)
            var size = uLong(capacity)
            let code = result.withUnsafeMutableBytes { out in
                source.withUnsafeBytes { input in
                    uncompress(
                        out.bindMemory(to: Bytef.self).baseAddress, &size, input.bindMemory(to: Bytef.self).baseAddress,
                        uLong(source.count))
                }
            }
            if code == Z_BUF_ERROR {
                capacity *= 2
                continue
            }
            guard code == Z_OK else { throw PlainError("A version-history object is damaged. Archive preserved.") }
            result.count = Int(size)
            guard Insecure.SHA1.hash(data: result).hexString == oid,
                let zero = result.firstIndex(of: 0), let header = String(data: result[..<zero], encoding: .utf8)
            else { throw PlainError("A history object failed integrity validation.") }
            let fields = header.split(separator: " ")
            let body = Data(result.dropFirst(zero + 1))
            guard fields.count == 2, Int(fields[1]) == body.count else {
                throw PlainError("Invalid history object length.")
            }
            return (String(fields[0]), body)
        }
        throw PlainError("Version object exceeds the supported expanded size.")
    }
    static func bytes(_ oid: String) throws -> Data {
        guard validID(oid) else { throw PlainError("Invalid Git identity.") }
        let chars = Array(oid)
        return Data(stride(from: 0, to: 40, by: 2).map { UInt8(String(chars[$0...$0 + 1]), radix: 16)! })
    }
    func tree(_ entries: [String: String]) throws -> String {
        var body = Data()
        for name in entries.keys.sorted() {
            body += Data("100644 \(name)\0".utf8)
            body += try Self.bytes(entries[name]!)
        }
        return try object("tree", body)
    }
    func entries(_ oid: String) throws -> [String: String] {
        let (type, data) = try read(oid)
        guard type == "tree" else { throw PlainError("Invalid version tree.") }
        var offset = 0
        var entries: [String: String] = [:]
        while offset < data.count {
            guard let zero = data[offset...].firstIndex(of: 0), zero + 21 <= data.count,
                let name = String(data: data[offset..<zero], encoding: .utf8), name.hasPrefix("100644 ")
            else { throw PlainError("Invalid version tree entry.") }
            let key = String(name.dropFirst(7))
            guard !key.contains("/"), entries[key] == nil else { throw PlainError("Invalid version filename.") }
            entries[key] = data[(zero + 1)..<(zero + 21)].hexString
            offset = zero + 21
        }
        return entries
    }
    struct Commit {
        var oid: String
        var tree: String
        var parent: String?
    }
    func commit(tree: String, parent: String?, date: Date) throws -> String {
        let stamp = Int(date.timeIntervalSince1970)
        return try object(
            "commit",
            Data(
                ("tree \(tree)\n" + (parent.map { "parent \($0)\n" } ?? "")
                    + "author Plain Things <local@plainthings.invalid> \(stamp) +0000\ncommitter Plain Things <local@plainthings.invalid> \(stamp) +0000\n\nEncrypted version\n")
                    .utf8))
    }
    func readCommit(_ oid: String) throws -> Commit {
        let (type, body) = try read(oid)
        guard type == "commit", let text = String(data: body, encoding: .utf8) else {
            throw PlainError("Invalid history commit.")
        }
        let lines = text.components(separatedBy: "\n")
        let parents = lines.filter { $0.hasPrefix("parent ") }
        guard let first = lines.first, first.hasPrefix("tree "), parents.count <= 1 else {
            throw PlainError("Unsupported history topology.")
        }
        let tree = String(first.dropFirst(5))
        guard Self.validID(tree) else { throw PlainError("Invalid history tree identity.") }
        let parent = parents.first.map { String($0.dropFirst(7)) }
        guard parent.map(Self.validID) ?? true else { throw PlainError("Invalid parent identity.") }
        return Commit(oid: oid, tree: tree, parent: parent)
    }
    func chain(_ buffer: UUID) throws -> [Commit] {
        try validate()
        var result: [Commit] = []
        var seen = Set<String>()
        var next = try tip(buffer)
        while let oid = next {
            guard seen.insert(oid).inserted, result.count < 100_000 else {
                throw PlainError("Invalid or excessive version chain.")
            }
            let commit = try readCommit(oid)
            result.append(commit)
            next = commit.parent
        }
        return result
    }
    private func ref(_ buffer: UUID) -> String {
        "refs/heads/b" + buffer.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
    func tip(_ buffer: UUID) throws -> String? {
        let url = try safe(ref(buffer))
        guard fm.fileExists(atPath: url.path) else { return nil }
        let oid = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validID(oid) else { throw PlainError("Invalid saved-version reference.") }
        return oid
    }
    func advance(_ buffer: UUID, to oid: String?) throws {
        if let oid {
            guard Self.validID(oid) else { throw PlainError("Invalid version commit.") }
            try write(Data("\(oid)\n".utf8), path: ref(buffer))
        } else if fm.fileExists(atPath: try safe(ref(buffer)).path) {
            try fm.removeItem(at: safe(ref(buffer)))
        }
    }
    func buffers() throws -> [UUID] {
        try validate()
        return try fm.contentsOfDirectory(atPath: safe("refs/heads").path).map { name in
            let hex = String(name.dropFirst())
            guard name.hasPrefix("b"), hex.count == 32 else {
                throw PlainError("Unknown history reference. Archive preserved.")
            }
            let c = Array(hex)
            let text = [
                String(c[0..<8]), String(c[8..<12]), String(c[12..<16]), String(c[16..<20]), String(c[20..<32]),
            ].joined(separator: "-")
            guard let id = UUID(uuidString: text) else { throw PlainError("Invalid buffer history reference.") }
            return id
        }
    }
    func prune() throws {
        // Validate every retained graph before deleting any unreachable object.
        var keep = Set<String>()
        for buffer in try buffers() {
            for c in try chain(buffer) {
                keep.insert(c.oid)
                keep.insert(c.tree)
                for oid in try entries(c.tree).values where keep.insert(oid).inserted { _ = try read(oid) }
            }
        }
        for folder in try fm.contentsOfDirectory(at: safe("objects"), includingPropertiesForKeys: nil) {
            let prefix = folder.lastPathComponent
            guard prefix.count == 2, prefix.allSatisfy({ "0123456789abcdef".contains($0) }) else {
                throw PlainError("Unknown Git storage layout. Archive preserved.")
            }
            for file in try fm.contentsOfDirectory(at: safe("objects/\(prefix)"), includingPropertiesForKeys: nil) {
                let oid = prefix + file.lastPathComponent
                guard Self.validID(oid) else { throw PlainError("Unknown history object. Archive preserved.") }
                _ = try safe("objects/\(prefix)/\(file.lastPathComponent)")
                if !keep.contains(oid) { try fm.removeItem(at: file) }
            }
        }
    }
    func size() throws -> Int64 {
        _ = try safe()
        guard
            let walk = fm.enumerator(
                at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walk {
            let v = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey, .isRegularFileKey])
            guard v.isSymbolicLink != true else { throw PlainError("History contains a symbolic link.") }
            if v.isRegularFile == true { total += Int64(v.fileSize ?? 0) }
        }
        return total
    }
}
