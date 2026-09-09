import Foundation
import GRDB

/// The app's SQLite database (via GRDB). Holds Lumen-owned metadata
/// (favorites/ratings/labels/tags/albums). The library and EXIF caches live
/// in separate binary/plist files managed by LibraryCache, NOT here.
/// `DatabaseQueue` serializes all access, so it's safe from any thread.
final class AppDatabase {
    static let shared = AppDatabase()

    private(set) var queue: DatabaseQueue
    let fileURL: URL
    private(set) var openingError: String?

    convenience init() {
        self.init(fileURL: AppDirectories.lumenSupport().appendingPathComponent("lumen.sqlite"))
    }

    /// The file URL seam lets corruption/open/migration recovery run on isolated fixtures.
    init(fileURL: URL) {
        self.fileURL = fileURL
        do {
            var config = Configuration()
            config.busyMode = .timeout(2)
            let disk = try DatabaseQueue(path: fileURL.path, configuration: config)
            if try disk.read({ try $0.tableExists("photo_meta") && !$0.tableExists("photo_catalog") }) {
                let beforeUpgrade = fileURL.deletingLastPathComponent()
                    .appendingPathComponent("Backups/Lumen-\(Int(Date().timeIntervalSince1970))-before-upgrade.sqlite")
                try MetadataBackup.create(from: disk, to: beforeUpgrade)
            }
            try Self.migrate(disk)
            let integrity = try disk.read { try String.fetchOne($0, sql: "PRAGMA quick_check") }
            guard integrity == "ok" else { throw StorageError.invalidBackup }
            queue = disk
        } catch {
            openingError = error.localizedDescription
            // Browsing remains available, but MetadataStore blocks writes to this
            // fallback. Never imply that changes to it will survive a restart.
            queue = try! Self.inMemoryQueue()
        }
    }

    enum StorageError: LocalizedError {
        case unavailable, invalidBackup
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Metadata storage is unavailable. Restore a backup or check disk access."
            case .invalidBackup: return "This is not a valid Lumen database backup."
            }
        }
    }

    func reopen() throws {
        let fresh = AppDatabase(fileURL: fileURL)
        guard fresh.openingError == nil else { throw StorageError.unavailable }
        try queue.close()
        queue = fresh.queue; openingError = nil
    }

    /// Prepare and verify the replacement before closing the live database.
    /// The old database and its journals are retained in Recovery, even when
    /// corrupt. A failed replacement rolls the original files back into place.
    func restore(from backup: URL) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        let candidate = dir.appendingPathComponent(".restore-\(UUID().uuidString).sqlite")
        defer { try? fm.removeItem(at: candidate) }
        var config = Configuration(); config.readonly = true
        let source = try DatabaseQueue(path: backup.path, configuration: config)
        try MetadataBackup.validate(source)
        try MetadataBackup.create(from: source, to: candidate)
        try source.close()
        let prepared = try DatabaseQueue(path: candidate.path)
        try Self.migrate(prepared)
        try MetadataBackup.validate(prepared)
        try prepared.close()

        let archive = dir.appendingPathComponent("Recovery/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        try queue.close()
        var archived: [(URL, URL)] = []
        var installed = false
        do {
            for suffix in ["", "-wal", "-shm"] {
                let original = URL(fileURLWithPath: fileURL.path + suffix)
                if fm.fileExists(atPath: original.path) {
                    let saved = archive.appendingPathComponent(original.lastPathComponent)
                    try fm.moveItem(at: original, to: saved)
                    archived.append((original, saved))
                }
            }
            try fm.moveItem(at: candidate, to: fileURL)
            installed = true
            let replacement = try DatabaseQueue(path: fileURL.path)
            try MetadataBackup.validate(replacement)
            queue = replacement
            openingError = nil
        } catch {
            if installed {
                try? fm.moveItem(at: fileURL, to: archive.appendingPathComponent("failed-restore.sqlite"))
            }
            for (original, saved) in archived.reversed() { try? fm.moveItem(at: saved, to: original) }
            if let original = try? DatabaseQueue(path: fileURL.path),
               (try? MetadataBackup.validate(original)) != nil { queue = original }
            else { queue = try Self.inMemoryQueue(); openingError = error.localizedDescription }
            throw error
        }
    }

    /// An isolated in-memory database carrying the current schema. Used by tests
    /// so they never touch the user's real `lumen.sqlite`.
    static func inMemoryQueue() throws -> DatabaseQueue {
        let queue = try DatabaseQueue()
        try migrate(queue)
        return queue
    }

    /// Apply the schema migrations to a queue (shared by the live DB and tests).
    static func migrate(_ queue: DatabaseQueue) throws {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE photo_meta (
                    path TEXT PRIMARY KEY,
                    favorite INTEGER NOT NULL DEFAULT 0,
                    rating INTEGER NOT NULL DEFAULT 0,
                    label TEXT NOT NULL DEFAULT 'none',
                    tags TEXT NOT NULL DEFAULT '[]'
                );
                CREATE TABLE album (
                    id TEXT PRIMARY KEY,
                    name TEXT NOT NULL,
                    position INTEGER NOT NULL
                );
                CREATE TABLE album_photo (
                    album_id TEXT NOT NULL,
                    path TEXT NOT NULL,
                    position INTEGER NOT NULL,
                    PRIMARY KEY (album_id, path)
                );
                """)
        }
        migrator.registerMigration("v2-rejected") { db in
            try db.execute(sql: "ALTER TABLE photo_meta ADD COLUMN rejected INTEGER NOT NULL DEFAULT 0;")
        }
        migrator.registerMigration("v3-oplog") { db in
            // Append-only history of metadata-organizing actions. `payload` is
            // the per-path PhotoMeta BEFORE the action (JSON), so each entry can
            // be reverted without touching the photo files. Photo files are
            // never recorded here — only Lumen-owned metadata.
            try db.execute(sql: """
                CREATE TABLE op_log (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    ts REAL NOT NULL,
                    kind TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    payload TEXT NOT NULL,
                    undone INTEGER NOT NULL DEFAULT 0
                );
                """)
        }
        migrator.registerMigration("v4-oplog-affected") { db in
            // Record the affected-photo count in its own column so the history view
            // never has to JSON-decode the (up to 5000-entry) payload just to count
            // it. Backfill existing rows once by counting top-level JSON keys —
            // without materializing PhotoMeta — so old entries keep their counts.
            try db.execute(sql: "ALTER TABLE op_log ADD COLUMN affected INTEGER NOT NULL DEFAULT 0;")
            let rows = try Row.fetchAll(db, sql: "SELECT id, payload FROM op_log")
            for row in rows {
                let payload: String = row["payload"]
                guard !payload.isEmpty, let data = payload.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                try db.execute(sql: "UPDATE op_log SET affected = ? WHERE id = ?",
                               arguments: [obj.count, row["id"]])
            }
        }
        migrator.registerMigration("v5-album-photo-path-index") { db in
            // album_photo's PK is (album_id, path), so path-only lookups (used by
            // rename/forget on every file move/delete) can't use it and full-scan
            // the table. A dedicated path index makes those O(log n).
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_album_photo_path ON album_photo(path);")
        }
        migrator.registerMigration("v6-safe-history-catalog") { db in
            try db.execute(sql: """
                ALTER TABLE op_log ADD COLUMN undo_format INTEGER NOT NULL DEFAULT 0;
                CREATE TABLE op_log_photo (
                    log_id INTEGER NOT NULL REFERENCES op_log(id) ON DELETE CASCADE,
                    path TEXT NOT NULL,
                    PRIMARY KEY(log_id, path)
                );
                CREATE INDEX idx_op_log_photo_path ON op_log_photo(path);
                CREATE TABLE photo_catalog (
                    path TEXT PRIMARY KEY,
                    imported_at REAL,
                    review_state TEXT NOT NULL DEFAULT 'unreviewed',
                    reviewed_at REAL
                );
                """)
        }
        try migrator.migrate(queue)
    }
}
