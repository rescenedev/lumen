import Foundation
import GRDB

/// SQLite's backup API includes committed WAL pages. Never copy just the live
/// .sqlite file: that can omit the most recent metadata changes.
enum MetadataBackup {
    static func validate(_ queue: DatabaseQueue) throws {
        try queue.read { db in
            guard try String.fetchOne(db, sql: "PRAGMA quick_check") == "ok",
                  try db.tableExists("photo_meta"), try db.tableExists("album"),
                  try db.tableExists("album_photo") else { throw AppDatabase.StorageError.invalidBackup }
            _ = try Row.fetchAll(db, sql: "SELECT path, favorite, rating, label, tags FROM photo_meta LIMIT 1")
            _ = try Row.fetchAll(db, sql: "SELECT id, name, position FROM album LIMIT 1")
        }
    }

    static func create(from source: DatabaseQueue, to destination: URL) throws {
        let fm = FileManager.default
        guard destination.resolvingSymlinksInPath().path != URL(fileURLWithPath: source.path).resolvingSymlinksInPath().path else {
            throw AppDatabase.StorageError.invalidBackup
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".backup-\(UUID().uuidString).sqlite")
        defer { try? fm.removeItem(at: temp) }
        let target = try DatabaseQueue(path: temp.path)
        try source.backup(to: target)
        try validate(target)
        try target.close()
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else { try fm.moveItem(at: temp, to: destination) }
    }

    static func automatic(from source: DatabaseQueue, directory: URL, now: Date = Date()) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let existing = backups(in: directory)
        if let newest = existing.first,
           let modified = try newest.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           now.timeIntervalSince(modified) < 86_400 { return newest }
        let destination = directory.appendingPathComponent("Lumen-\(Int(now.timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).sqlite")
        try create(from: source, to: destination)
        // Keep at least the new verified snapshot before pruning older backups.
        for old in backups(in: directory).dropFirst(14) { try? fm.removeItem(at: old) }
        return destination
    }

    static func backups(in directory: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.pathExtension == "sqlite" && $0.lastPathComponent.hasPrefix("Lumen-") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
