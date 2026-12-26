import Foundation

struct HistorySchedule {
    struct Entry {
        var token = UUID()
        var idle: Date
        let periodic: Date
        var eligible = Date.distantPast
        var due: Date { max(eligible, min(idle, periodic)) }
    }
    var entries: [UUID: Entry] = [:]
    var next: Dictionary<UUID, Entry>.Element? { entries.min { $0.value.due < $1.value.due } }

    mutating func changed(_ id: UUID, now: Date = Date()) {
        var entry = entries[id] ?? Entry(idle: now, periodic: now.addingTimeInterval(300))
        entry.token = UUID()
        entry.idle = now.addingTimeInterval(30)
        entries[id] = entry
    }
    mutating func deferUntil(_ id: UUID, _ date: Date) { entries[id]?.eligible = date }
}
