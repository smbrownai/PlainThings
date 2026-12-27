import Foundation

public struct SidebarOrder: RawRepresentable, Equatable, Sendable {
    public enum Field: String, CaseIterable, Sendable {
        case created, modified, name, size

        public var label: String {
            switch self {
            case .created: "Date Created"
            case .modified: "Date Modified"
            case .name: "Buffer Name"
            case .size: "Buffer Size"
            }
        }
    }

    public static let preferenceKey = "sidebarBufferOrder"
    public var field: Field
    public var ascending: Bool

    public init(field: Field = .created, ascending: Bool = true) {
        self.field = field
        self.ascending = ascending
    }

    // Keep the original eight stored values so existing preferences survive updates.
    public var rawValue: String { field.rawValue + (ascending ? "Ascending" : "Descending") }

    public init?(rawValue: String) {
        let suffix = rawValue.hasSuffix("Ascending") ? "Ascending" : "Descending"
        guard rawValue.hasSuffix(suffix),
              let field = Field(rawValue: String(rawValue.dropLast(suffix.count))) else { return nil }
        self.init(field: field, ascending: suffix == "Ascending")
    }

    /// Stable ordering of all visible buffers, independent of Quick Access.
    public func rows(_ notes: [NoteBuffer]) -> [NoteBuffer] {
        switch field {
        case .created: return notes.sorted { ascending ? $0.created < $1.created : $0.created > $1.created }
        case .modified: return notes.sorted { ascending ? $0.modified < $1.modified : $0.modified > $1.modified }
        case .name:
            let direction: ComparisonResult = ascending ? .orderedAscending : .orderedDescending
            return notes.sorted { $0.title.localizedStandardCompare($1.title) == direction }
        case .size:
            let sizes = notes.map { $0.text.utf8.count }
            return notes.indices.sorted {
                ascending ? sizes[$0] < sizes[$1] : sizes[$0] > sizes[$1]
            }.map { notes[$0] }
        }
    }
}

public enum BufferHashtags {
    public static func normalize(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed).lowercased()
        guard !value.isEmpty, value.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
        return value.precomposedStringWithCanonicalMapping
    }

    public static func all(in notes: [NoteBuffer]) -> [String] {
        Set(notes.flatMap { $0.hashtags ?? [] }).sorted()
    }

    public struct Group: Identifiable {
        public let id: String
        public let notes: [NoteBuffer]
        public var title: String { id.isEmpty ? "Untagged" : "#" + id }
    }

    public static func groups(in ordered: [NoteBuffer]) -> [Group] {
        var buckets: [String: [NoteBuffer]] = [:]
        for note in ordered {
            for tag in note.hashtags ?? [""] { buckets[tag, default: []].append(note) }
        }
        var keys = buckets.keys.filter { !$0.isEmpty }.sorted()
        if buckets[""] != nil { keys.append("") }
        return keys.map { Group(id: $0, notes: buckets[$0] ?? []) }
    }
}

public struct BufferFilter: Sendable {
    public let tags: [String]
    public let text: String

    public init(_ query: String, literal: Bool = false) {
        if literal { tags = []; text = query; return }
        let parts = query.split(whereSeparator: \.isWhitespace)
        tags = parts.filter { $0.hasPrefix("#") && $0.count > 1 }.map { $0.dropFirst().lowercased() }
        text = parts.contains(where: { $0.hasPrefix("#") })
            ? parts.filter { !$0.hasPrefix("#") }.joined(separator: " ") : query
    }

    public func matchingIDs(in notes: [NoteBuffer]) async throws -> Set<UUID> {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            var ids = Set<UUID>()
            for note in notes {
                try Task.checkCancellation()
                if matches(note) { ids.insert(note.id) }
            }
            return ids
        }
        let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        return result
    }

    public func matches(_ note: NoteBuffer) -> Bool {
        tags.allSatisfy { note.hashtags?.contains($0) == true }
            && (text.isEmpty || note.title.localizedCaseInsensitiveContains(text) || note.text.localizedCaseInsensitiveContains(text))
    }
}
