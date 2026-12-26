import Foundation

public enum VersionComparison {
    // Bound worst-case diff work; larger inputs use read-only side-by-side views.
    public static func unified(old: String, new: String) -> String? {
        guard old.utf8.count + new.utf8.count <= 256 * 1024 else { return nil }
        let before = old.components(separatedBy: "\n"), after = new.components(separatedBy: "\n")
        guard before.count + after.count <= 2_000 else { return nil }
        let changes = after.difference(from: before)
        var removed = Set<Int>(), added = Set<Int>()
        for change in changes { switch change { case .remove(let i, _, _): removed.insert(i); case .insert(let i, _, _): added.insert(i) } }
        var i = 0, j = 0, lines: [String] = []
        while i < before.count || j < after.count {
            if i < before.count && removed.contains(i) { lines.append("− " + before[i]); i += 1 }
            else if j < after.count && added.contains(j) { lines.append("+ " + after[j]); j += 1 }
            else if i < before.count && j < after.count { lines.append("  " + before[i]); i += 1; j += 1 }
            else { break }
        }
        return lines.joined(separator: "\n")
    }
}
