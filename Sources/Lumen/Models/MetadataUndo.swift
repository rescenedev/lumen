import Foundation

/// A history entry stores the fields before and after its own change. Reversal
/// merges with current metadata and refuses conflicting edits atomically.
enum MetadataUndo {
    struct Change: Codable, Equatable {
        var before: PhotoMeta?
        var after: PhotoMeta?
    }
    struct Payload: Codable {
        var version = 2
        var changes: [String: Change]
    }
    struct Conflict: LocalizedError {
        let path: String
        var errorDescription: String? {
            "This photo has newer changes to the same field: \((path as NSString).lastPathComponent). Nothing was reverted."
        }
    }

    static func reverting(_ change: Change, current: PhotoMeta, path: String) throws -> PhotoMeta {
        let before = change.before ?? PhotoMeta(), after = change.after ?? PhotoMeta()
        var result = current
        func revert<T: Equatable>(_ key: WritableKeyPath<PhotoMeta, T>) throws {
            guard before[keyPath: key] != after[keyPath: key] else { return }
            guard current[keyPath: key] == after[keyPath: key] else { throw Conflict(path: path) }
            result[keyPath: key] = before[keyPath: key]
        }
        try revert(\.favorite)
        try revert(\.rating)
        try revert(\.label)
        try revert(\.rejected)
        let added = Set(after.tags).subtracting(before.tags)
        let removed = Set(before.tags).subtracting(after.tags)
        guard added.isSubset(of: Set(current.tags)), removed.isDisjoint(with: current.tags) else {
            throw Conflict(path: path)
        }
        result.tags.removeAll { added.contains($0) }
        result.tags.append(contentsOf: before.tags.filter { removed.contains($0) })
        return result
    }
}
