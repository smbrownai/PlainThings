import Foundation

public enum SidebarOrder: String, CaseIterable, Sendable {
    case createdAscending, createdDescending
    case modifiedAscending, modifiedDescending
    case nameAscending, nameDescending
    case sizeAscending, sizeDescending

    public static let preferenceKey = "sidebarBufferOrder"

    public var label: String {
        switch self {
        case .createdAscending: "Date Created (ascending)"
        case .createdDescending: "Date Created (descending)"
        case .modifiedAscending: "Date Modified (ascending)"
        case .modifiedDescending: "Date Modified (descending)"
        case .nameAscending: "Buffer Name (ascending)"
        case .nameDescending: "Buffer Name (descending)"
        case .sizeAscending: "Buffer Size (ascending)"
        case .sizeDescending: "Buffer Size (descending)"
        }
    }

    /// Order only the visible rows. Neither the library nor its pin order is mutated.
    public func rows(_ notes: [NoteBuffer], pins: [UUID], grouped: Bool = false) -> (pinned: [NoteBuffer], others: [NoteBuffer]) {
        let pinSet = Set(pins)
        var pinned: [UUID: NoteBuffer] = [:]
        var others: [NoteBuffer] = []
        for note in notes {
            let isPinned = pinSet.contains(note.id)
            if isPinned { pinned[note.id] = note }
            // Grouped sections include pinned buffers in their normal sort order too.
            if grouped || !isPinned { others.append(note) }
        }
        // Swift's stable sort keeps equal rows in library order.
        switch self {
        case .createdAscending: others.sort { $0.created < $1.created }
        case .createdDescending: others.sort { $0.created > $1.created }
        case .modifiedAscending: others.sort { $0.modified < $1.modified }
        case .modifiedDescending: others.sort { $0.modified > $1.modified }
        case .nameAscending: others.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .nameDescending: others.sort { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        case .sizeAscending, .sizeDescending:
            let sizes = others.map { $0.text.utf8.count }
            others = others.indices.sorted {
                self == .sizeAscending ? sizes[$0] < sizes[$1] : sizes[$0] > sizes[$1]
            }.map { others[$0] }
        }
        return (pins.compactMap { pinned[$0] }, others)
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
