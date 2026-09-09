import Foundation
import GRDB

/// Commit-first store: speculative changes never enter the UI's read mirror.
/// Expensive file work belongs in services; this store owns atomic catalog writes.
final class MetadataStore {
    private var db: DatabaseQueue
    private let owner: AppDatabase?
    private var itemsCache: [String: PhotoMeta] = [:]
    private var albumsCache: [Album] = []
    private(set) var catalog: [String: PhotoCatalogEntry] = [:]
    private(set) var lastWriteSucceeded = true
    private(set) var storageError: String?
    private(set) var lastUndoError: String?
    var onFirstWriteFailure: (() -> Void)?
    var onStorageChange: ((String?) -> Void)?
    private var reportedWriteFailure = false
    private var loadedSuccessfully = false
    var writesPaused = false
    static let maxLoggedPaths = 5_000

    init(database: AppDatabase = .shared) {
        owner = database
        db = database.queue
        storageError = database.openingError
        reload()
        if database.openingError == nil { migrateLegacyJSONIfNeeded() }
    }

    init(queue: DatabaseQueue) {
        owner = nil
        db = queue
        reload()
    }

    var items: [String: PhotoMeta] { itemsCache }
    var albums: [Album] { albumsCache }
    var databaseQueue: DatabaseQueue { db }
    var isPersistent: Bool { owner?.openingError == nil }
    func meta(for path: String) -> PhotoMeta { itemsCache[path] ?? PhotoMeta() }

    @discardableResult
    private func write(_ updates: (Database) throws -> Void) -> Bool {
        do {
            guard !writesPaused, isPersistent, loadedSuccessfully else { throw AppDatabase.StorageError.unavailable }
            try db.write(updates)
            lastWriteSucceeded = true
            if storageError != nil {
                storageError = nil
                reportedWriteFailure = false
                onStorageChange?(nil)
            }
            return true
        } catch {
            lastWriteSucceeded = false
            storageError = error.localizedDescription
            onStorageChange?(storageError)
            NSLog("Lumen: metadata write failed: \(error)")
            if !reportedWriteFailure {
                reportedWriteFailure = true
                onFirstWriteFailure?()
            }
            return false
        }
    }

    private static func put(_ meta: PhotoMeta, path: String, in db: Database) throws {
        if meta.isEmpty {
            try db.execute(sql: "DELETE FROM photo_meta WHERE path = ?", arguments: [path])
        } else {
            let tags = String(decoding: try JSONEncoder().encode(meta.tags), as: UTF8.self)
            try db.execute(sql: """
                INSERT INTO photo_meta (path, favorite, rating, label, tags, rejected) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(path) DO UPDATE SET favorite=excluded.favorite, rating=excluded.rating,
                    label=excluded.label, tags=excluded.tags, rejected=excluded.rejected
                """, arguments: [path, meta.favorite, meta.rating, meta.label.rawValue, tags, meta.rejected])
        }
    }

    @discardableResult
    func update(_ path: String, _ transform: (inout PhotoMeta) -> Void) -> Bool {
        var next = meta(for: path)
        transform(&next)
        guard write({ try Self.put(next, path: path, in: $0) }) else { return false }
        itemsCache[path] = next.isEmpty ? nil : next
        return true
    }

    @discardableResult
    func update(paths: [String], logAs log: (kind: OperationLogEntry.Kind, summary: String)? = nil,
                _ transform: (inout PhotoMeta) -> Void) -> Int64? {
        lastWriteSucceeded = true
        var changes: [String: MetadataUndo.Change] = [:]
        for path in Set(paths) {
            let before = itemsCache[path]
            var after = before ?? PhotoMeta()
            transform(&after)
            guard after != (before ?? PhotoMeta()) else { continue }
            changes[path] = .init(before: before, after: after.isEmpty ? nil : after)
        }
        guard !changes.isEmpty else { return nil }
        var logID: Int64?
        guard write({ db in
            for (path, change) in changes { try Self.put(change.after ?? PhotoMeta(), path: path, in: db) }
            if let log {
                let undoable = changes.count <= Self.maxLoggedPaths
                let payload = undoable
                    ? String(decoding: try JSONEncoder().encode(MetadataUndo.Payload(changes: changes)), as: UTF8.self) : ""
                try db.execute(sql: """
                    INSERT INTO op_log (ts, kind, summary, payload, affected, undone, undo_format)
                    VALUES (?, ?, ?, ?, ?, 0, ?)
                    """, arguments: [Date().timeIntervalSince1970, log.kind.rawValue, log.summary,
                                      payload, changes.count, undoable ? 2 : 0])
                logID = db.lastInsertedRowID
                if undoable, let logID {
                    for path in changes.keys {
                        try db.execute(sql: "INSERT INTO op_log_photo(log_id, path) VALUES (?, ?)", arguments: [logID, path])
                    }
                }
            }
        }) else { return nil }
        for (path, change) in changes { itemsCache[path] = change.after }
        return logID
    }

    func recentOperations(limit: Int = 200) -> [OperationLogEntry] {
        (try? db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, ts, kind, summary, affected, undone, undo_format,
                       length(payload) > 0 AS has_payload
                FROM op_log ORDER BY id DESC LIMIT ?
                """, arguments: [limit]).map { row in
                let available = (row["undo_format"] as Int) == 2 && (row["has_payload"] as Bool)
                return OperationLogEntry(id: row["id"], date: Date(timeIntervalSince1970: row["ts"]),
                    kind: OperationLogEntry.Kind(rawValue: row["kind"]) ?? .other,
                    summary: row["summary"], affectedCount: row["affected"], undone: row["undone"],
                    canRevert: available,
                    unavailableReason: available ? nil : "No safe undo record")
            }
        }) ?? []
    }

    func canUndo(_ id: Int64) -> Bool {
        (try? db.read { try Bool.fetchOne($0, sql: """
            SELECT undone = 0 AND undo_format = 2 AND length(payload) > 0 FROM op_log WHERE id = ?
            """, arguments: [id]) }) ?? false
    }

    @discardableResult
    func undoOperation(_ id: Int64) -> [String] {
        lastUndoError = nil
        do {
            guard let text = try db.read({ try String.fetchOne($0, sql: """
                SELECT payload FROM op_log WHERE id = ? AND undone = 0 AND undo_format = 2
                """, arguments: [id]) }), !text.isEmpty else {
                lastUndoError = "This action has no safe undo record."
                return []
            }
            let payload = try JSONDecoder().decode(MetadataUndo.Payload.self, from: Data(text.utf8))
            guard payload.version == 2 else { throw AppDatabase.StorageError.invalidBackup }
            var restored: [String: PhotoMeta] = [:]
            for (path, change) in payload.changes {
                restored[path] = try MetadataUndo.reverting(change, current: meta(for: path), path: path)
            }
            guard write({ db in
                for (path, meta) in restored { try Self.put(meta, path: path, in: db) }
                try db.execute(sql: "UPDATE op_log SET undone = 1 WHERE id = ?", arguments: [id])
            }) else { lastUndoError = storageError; return [] }
            for (path, meta) in restored { itemsCache[path] = meta.isEmpty ? nil : meta }
            return Array(restored.keys)
        } catch { lastUndoError = error.localizedDescription; return [] }
    }

    func clearOperationHistory() { write { try $0.execute(sql: "DELETE FROM op_log") } }

    func allTags() -> [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for meta in itemsCache.values { for tag in meta.tags { counts[tag, default: 0] += 1 } }
        return counts.map { ($0.key, $0.value) }.sorted { $0.tag.localizedStandardCompare($1.tag) == .orderedAscending }
    }

    func addAlbum(named name: String) -> Album {
        let album = Album(name: name)
        if write({ try $0.execute(sql: "INSERT INTO album(id, name, position) VALUES (?, ?, ?)",
                                  arguments: [album.id.uuidString, name, albumsCache.count]) }) {
            albumsCache.append(album)
        }
        return album
    }

    func renameAlbum(_ id: UUID, to name: String) {
        guard let index = albumsCache.firstIndex(where: { $0.id == id }) else { return }
        if write({ try $0.execute(sql: "UPDATE album SET name = ? WHERE id = ?", arguments: [name, id.uuidString]) }) {
            albumsCache[index].name = name
        }
    }

    func deleteAlbum(_ id: UUID) {
        if write({ db in
            try db.execute(sql: "DELETE FROM album WHERE id = ?", arguments: [id.uuidString])
            try db.execute(sql: "DELETE FROM album_photo WHERE album_id = ?", arguments: [id.uuidString])
        }) { albumsCache.removeAll { $0.id == id } }
    }

    func addToAlbum(_ id: UUID, paths: [String]) {
        guard let index = albumsCache.firstIndex(where: { $0.id == id }) else { return }
        let existing = Set(albumsCache[index].photoPaths)
        var seen = Set<String>()
        let added = paths.filter { !existing.contains($0) && seen.insert($0).inserted }
        guard !added.isEmpty else { return }
        let base = albumsCache[index].photoPaths.count
        if write({ db in
            for (offset, path) in added.enumerated() {
                try db.execute(sql: "INSERT INTO album_photo(album_id, path, position) VALUES (?, ?, ?)",
                               arguments: [id.uuidString, path, base + offset])
            }
        }) { albumsCache[index].photoPaths.append(contentsOf: added) }
    }

    func removeFromAlbum(_ id: UUID, paths: [String]) {
        guard let index = albumsCache.firstIndex(where: { $0.id == id }) else { return }
        let removed = Set(paths)
        if write({ db in
            for chunk in paths.chunked(500) {
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                try db.execute(sql: "DELETE FROM album_photo WHERE album_id = ? AND path IN (\(marks))",
                               arguments: StatementArguments([id.uuidString] + chunk))
            }
        }) { albumsCache[index].photoPaths.removeAll { removed.contains($0) } }
    }

    func rename(from: String, to: String) { rename(pairs: [(from, to)]) }

    @discardableResult
    func rename(pairs: [(from: String, to: String)]) -> Bool {
        guard !pairs.isEmpty else { return true }
        guard write({ db in
            for (from, to) in pairs {
                try Self.invalidateUndo(for: [from, to], in: db)
                for table in ["photo_meta", "album_photo", "photo_catalog"] {
                    try db.execute(sql: "UPDATE OR REPLACE \(table) SET path = ? WHERE path = ?", arguments: [to, from])
                }
            }
        }) else { return false }
        let mapping = Dictionary(pairs.map { ($0.from, $0.to) }, uniquingKeysWith: { _, last in last })
        for (from, to) in pairs {
            if let meta = itemsCache.removeValue(forKey: from) { itemsCache[to] = meta }
            if let entry = catalog.removeValue(forKey: from) { catalog[to] = entry }
        }
        for index in albumsCache.indices {
            albumsCache[index].photoPaths = albumsCache[index].photoPaths.map { mapping[$0] ?? $0 }
        }
        return true
    }

    @discardableResult
    func renamePrefix(from oldPrefix: String, to newPrefix: String) -> Bool {
        let paths = Set(itemsCache.keys).union(catalog.keys).union(albumsCache.flatMap(\.photoPaths))
        let pairs = paths.filter { $0.hasPrefix(oldPrefix) }.map {
            (from: $0, to: newPrefix + $0.dropFirst(oldPrefix.count))
        }
        return rename(pairs: pairs)
    }

    @discardableResult
    func forget(paths: [String]) -> Bool {
        guard write({ db in
            try Self.invalidateUndo(for: paths, in: db)
            for chunk in paths.chunked(500) {
                let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                for table in ["photo_meta", "album_photo"] {
                    try db.execute(sql: "DELETE FROM \(table) WHERE path IN (\(marks))", arguments: StatementArguments(chunk))
                }
            }
        }) else { return false }
        let removed = Set(paths)
        for path in paths { itemsCache.removeValue(forKey: path) }
        for index in albumsCache.indices { albumsCache[index].photoPaths.removeAll { removed.contains($0) } }
        return true
    }

    private static func invalidateUndo(for paths: [String], in db: Database) throws {
        for chunk in paths.chunked(500) {
            let marks = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try db.execute(sql: """
                UPDATE op_log SET undo_format = 0 WHERE id IN
                (SELECT log_id FROM op_log_photo WHERE path IN (\(marks)))
                """, arguments: StatementArguments(chunk))
        }
    }

    func albumMemberships(forPaths paths: [String]) -> [UUID: [String]] {
        let wanted = Set(paths)
        return Dictionary(uniqueKeysWithValues: albumsCache.compactMap { album in
            let paths = album.photoPaths.filter { wanted.contains($0) }
            return paths.isEmpty ? nil : (album.id, paths)
        })
    }

    @discardableResult
    func registerImport(paths: [String], at date: Date = Date()) -> Bool {
        let fresh = Set(paths).filter { catalog[$0]?.importedAt == nil }
        guard !fresh.isEmpty else { return true }
        guard write({ db in
            for path in fresh {
                try db.execute(sql: """
                    INSERT INTO photo_catalog(path, imported_at) VALUES (?, ?)
                    ON CONFLICT(path) DO UPDATE SET imported_at = COALESCE(photo_catalog.imported_at, excluded.imported_at)
                    """, arguments: [path, date.timeIntervalSince1970])
            }
        }) else { return false }
        for path in fresh {
            var entry = catalog[path] ?? PhotoCatalogEntry()
            entry.importedAt = date; catalog[path] = entry
        }
        return true
    }

    @discardableResult
    func setReview(_ state: ReviewState, paths: [String], at date: Date = Date()) -> Bool {
        guard write({ db in
            for path in Set(paths) {
                try db.execute(sql: """
                    INSERT INTO photo_catalog(path, review_state, reviewed_at) VALUES (?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET review_state=excluded.review_state, reviewed_at=excluded.reviewed_at
                    """, arguments: [path, state.rawValue, date.timeIntervalSince1970])
            }
        }) else { return false }
        for path in paths {
            var entry = catalog[path] ?? PhotoCatalogEntry()
            entry.reviewState = state; entry.reviewedAt = date; catalog[path] = entry
        }
        return true
    }

    @discardableResult
    func reload() -> Bool {
        do {
            let snapshot = try db.read { db -> ([String: PhotoMeta], [Album], [String: PhotoCatalogEntry]) in
                let decoder = JSONDecoder()
                var items: [String: PhotoMeta] = [:]
                for row in try Row.fetchAll(db, sql: "SELECT * FROM photo_meta") {
                    var meta = PhotoMeta()
                    meta.favorite = row["favorite"]; meta.rating = row["rating"]
                    meta.label = ColorLabel(rawValue: row["label"]) ?? .none
                    meta.rejected = row["rejected"]
                    meta.tags = try decoder.decode([String].self, from: Data((row["tags"] as String).utf8))
                    items[row["path"]] = meta
                }
                let albums = try Row.fetchAll(db, sql: "SELECT * FROM album ORDER BY position").compactMap { row -> Album? in
                    guard let id = UUID(uuidString: row["id"]) else { return nil }
                    let paths = try String.fetchAll(db, sql: "SELECT path FROM album_photo WHERE album_id = ? ORDER BY position",
                                                   arguments: [id.uuidString])
                    return Album(id: id, name: row["name"], photoPaths: paths)
                }
                var entries: [String: PhotoCatalogEntry] = [:]
                for row in try Row.fetchAll(db, sql: "SELECT * FROM photo_catalog") {
                    entries[row["path"]] = PhotoCatalogEntry(
                        importedAt: (row["imported_at"] as Double?).map(Date.init(timeIntervalSince1970:)),
                        reviewState: ReviewState(rawValue: row["review_state"]) ?? .unreviewed,
                        reviewedAt: (row["reviewed_at"] as Double?).map(Date.init(timeIntervalSince1970:)))
                }
                return (items, albums, entries)
            }
            itemsCache = snapshot.0; albumsCache = snapshot.1; catalog = snapshot.2
            loadedSuccessfully = true
            return true
        } catch {
            loadedSuccessfully = false
            storageError = error.localizedDescription
            onStorageChange?(storageError)
            return false
        }
    }

    /// Restore a deletion's metadata and album links in one transaction.
    @discardableResult
    func restoreDeleted(_ batch: DeletionBatch, paths: Set<String>) -> Bool {
        guard write({ db in
            for (path, meta) in batch.metas where paths.contains(path) && itemsCache[path] == nil {
                try Self.put(meta, path: path, in: db)
            }
            for (path, entry) in batch.catalog ?? [:] where paths.contains(path) && catalog[path] == nil {
                try db.execute(sql: "INSERT OR IGNORE INTO photo_catalog(path, imported_at, review_state, reviewed_at) VALUES (?, ?, ?, ?)",
                               arguments: [path, entry.importedAt?.timeIntervalSince1970, entry.reviewState.rawValue, entry.reviewedAt?.timeIntervalSince1970])
            }
            for (id, members) in batch.albumMemberships {
                let restored = members.filter { paths.contains($0) }
                guard !restored.isEmpty else { continue }
                try db.execute(sql: "INSERT OR IGNORE INTO album(id, name, position) VALUES (?, ?, ?)",
                               arguments: [id.uuidString, batch.albumNames[id] ?? "Recovered Album", albumsCache.count])
                var position = (try Int.fetchOne(db, sql: "SELECT MAX(position) FROM album_photo WHERE album_id = ?",
                                                 arguments: [id.uuidString]) ?? -1) + 1
                for path in restored {
                    try db.execute(sql: "INSERT OR IGNORE INTO album_photo(album_id, path, position) VALUES (?, ?, ?)",
                                   arguments: [id.uuidString, path, position])
                    position += 1
                }
            }
        }) else { return false }
        return reload()
    }

    @MainActor
    func retryStorageAccess() async throws {
        writesPaused = true
        defer { writesPaused = false }
        if let owner {
            try await Task.detached(priority: .userInitiated) { try owner.reopen() }.value
            db = owner.queue
        }
        guard reload() else { throw AppDatabase.StorageError.unavailable }
        try await db.write { try $0.execute(sql: "UPDATE photo_meta SET rating = rating WHERE 0") }
        storageError = nil; lastWriteSucceeded = true; reportedWriteFailure = false
        onStorageChange?(nil)
    }

    @MainActor
    func restore(from backup: URL) async throws {
        guard let owner else { throw AppDatabase.StorageError.unavailable }
        writesPaused = true
        defer { writesPaused = false }
        do {
            try await Task.detached(priority: .userInitiated) { try owner.restore(from: backup) }.value
            db = owner.queue
            storageError = nil
            reportedWriteFailure = false
            guard reload() else { throw AppDatabase.StorageError.invalidBackup }
            onStorageChange?(nil)
        } catch {
            db = owner.queue
            storageError = error.localizedDescription
            onStorageChange?(storageError)
            throw error
        }
    }

    private func migrateLegacyJSONIfNeeded() {
        migrateLegacy(from: (owner?.fileURL.deletingLastPathComponent() ?? AppDirectories.lumenSupport()).appendingPathComponent("library.json"))
    }

    @discardableResult
    func migrateLegacy(from url: URL) -> Bool {
        guard itemsCache.isEmpty, albumsCache.isEmpty,
              let data = try? Data(contentsOf: url) else { return false }
        struct Payload: Codable { var items: [String: PhotoMeta]; var albums: [Album] }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return false }
        guard write({ db in
            for (path, meta) in payload.items { try Self.put(meta, path: path, in: db) }
            for (position, album) in payload.albums.enumerated() {
                try db.execute(sql: "INSERT INTO album(id, name, position) VALUES (?, ?, ?)",
                               arguments: [album.id.uuidString, album.name, position])
                for (offset, path) in album.photoPaths.enumerated() {
                    try db.execute(sql: "INSERT INTO album_photo(album_id, path, position) VALUES (?, ?, ?)",
                                   arguments: [album.id.uuidString, path, offset])
                }
            }
        }) else { return false }
        reload()
        try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("bak"))
        return true
    }
}

private extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
