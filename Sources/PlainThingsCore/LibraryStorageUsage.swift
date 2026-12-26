import Foundation

/// A local snapshot. Only file metadata is needed, even for locked libraries.
public struct LibraryStorageUsage: Equatable, Sendable {
    public private(set) var buffers = 0
    public private(set) var versions = 0
    public private(set) var recovery = 0
    public private(set) var deleted = 0
    public private(set) var other = 0
    public var total: Int { buffers + versions + recovery + deleted + other }

    @concurrent public static func measure(at root: URL) async throws -> Self {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
            .fileAllocatedSizeKey, .fileSizeKey, .fileResourceIdentifierKey
        ]
        var failure: Error?
        guard let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys), errorHandler: { _, error in
                failure = error
                return false
            }
        ) else { throw CocoaError(.fileReadUnknown) }

        var result = Self()
        var seen = Set<AnyHashable>()
        var folder = ""
        while let file = files.nextObject() as? URL {
            try Task.checkCancellation()
            if files.level == 1 { folder = file.lastPathComponent }
            let values = try file.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            if let id = values.fileResourceIdentifier as? AnyHashable, !seen.insert(id).inserted { continue }
            guard let size = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize
            else { throw CocoaError(.fileReadUnknown) }
            switch folder {
            case "Buffers" where file.pathExtension == "previous": result.recovery += size
            case "Buffers": result.buffers += size
            case "VersionHistory.git": result.versions += size
            case "Recovery": result.recovery += size
            case "Recently Deleted": result.deleted += size
            default: result.other += size
            }
        }
        if let failure { throw failure }
        return result
    }
}
