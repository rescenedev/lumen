import Foundation
import CryptoKit
import Darwin

struct RecoveryMove: Codable, Sendable {
    var staged: URL
    var original: URL
    var identity: String?
}

struct DeletionBatch: Codable, Identifiable, Sendable {
    var id = UUID()
    var date = Date()
    var moves: [RecoveryMove] = []
    var restoredFiles: Set<String> = []
    var photos: [Photo] = []
    var metas: [String: PhotoMeta] = [:]
    var exifInfos: [String: ExifInfo] = [:]
    var albumMemberships: [UUID: [String]] = [:]
    var albumNames: [UUID: String] = [:]
    var catalog: [String: PhotoCatalogEntry]? = nil
}

/// Original files only move, never unlink. All destination paths and metadata
/// are journaled before the first move, so an interrupted batch is recoverable.
/// The journal is local; staged bytes stay on their original volume.
enum SafeDeletionService {
    static var recordsDirectory: URL {
        AppDirectories.lumenSupport().appendingPathComponent("Deleted Photos", isDirectory: true)
    }

    struct Result {
        var batch: DeletionBatch
        var succeeded: Set<String>
        var failures: [String: String]
    }

    static func move(_ snapshot: DeletionBatch, roots: [URL], journal: URL = recordsDirectory,
                     moveFile: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) throws -> Result {
        var batch = snapshot
        batch.moves = snapshot.photos.filter { !$0.isAsset }.map { photo in
            let suggested = LumenTrash.root(for: photo.url, roots: roots) ?? photo.folderURL
            var sourceInfo = stat(), rootInfo = stat()
            let sameVolume = lstat(photo.url.path, &sourceInfo) == 0 && stat(suggested.path, &rootInfo) == 0 && sourceInfo.st_dev == rootInfo.st_dev
            let root = sameVolume ? suggested : photo.folderURL
            let name = SHA256.hash(data: Data(photo.url.path.utf8)).map { String(format: "%02x", $0) }.joined()
            let staged = root.appendingPathComponent(LumenTrash.folderName, isDirectory: true)
                .appendingPathComponent("v2-\(batch.id.uuidString)", isDirectory: true)
                .appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent(photo.filename, isDirectory: false)
            return RecoveryMove(staged: staged, original: photo.url, identity: FileRenameService.identity(photo.url))
        }
        try save(batch, directory: journal) // a full disk here leaves every original untouched
        var result = Result(batch: batch, succeeded: [], failures: [:])
        for move in batch.moves {
            do {
                guard let identity = move.identity, FileRenameService.identity(move.original) == identity else { throw CocoaError(.fileReadNoSuchFile) }
                try FileManager.default.createDirectory(at: move.staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                try moveFile(move.original, move.staged)
                result.succeeded.insert(move.original.path)
            } catch { result.failures[move.original.path] = error.localizedDescription }
        }
        // Retain only actual moves when this write works. The original plan is
        // still sufficient for recovery if recording completion fails.
        var completed = batch
        completed.moves.removeAll { !result.succeeded.contains($0.original.path) }
        do {
            if completed.moves.isEmpty { try remove(batch.id, directory: journal) }
            else { try save(completed, directory: journal) }
        } catch { NSLog("Lumen: deletion completion journal failed: \(error)") }
        result.batch = completed
        return result
    }

    static func restore(_ batch: DeletionBatch, journal: URL = recordsDirectory,
                        moveFile: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) -> Result {
        var result = Result(batch: batch, succeeded: [], failures: [:])
        for move in batch.moves {
            do {
                if batch.restoredFiles.contains(move.original.path), let expected = move.identity, FileRenameService.identity(move.original) == expected {
                    result.succeeded.insert(move.original.path)
                    continue
                }
                // A collision, missing volume, or removed parent is a failure,
                // never permission to overwrite or create a fake mount point.
                guard !FileManager.default.fileExists(atPath: move.original.path),
                      FileManager.default.fileExists(atPath: move.original.deletingLastPathComponent().path) else {
                    throw CocoaError(.fileWriteFileExists)
                }
                if let expected = move.identity, FileRenameService.identity(move.staged) != expected { throw CocoaError(.fileReadUnknown) }
                try moveFile(move.staged, move.original)
                result.succeeded.insert(move.original.path)
            } catch { result.failures[move.original.path] = error.localizedDescription }
        }
        var progress = batch
        progress.restoredFiles.formUnion(result.succeeded)
        do { try save(progress, directory: journal) }
        catch { NSLog("Lumen: recovery progress journal failed: \(error)") }
        return result
    }

    static func save(_ batch: DeletionBatch, directory: URL = recordsDirectory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(batch).write(to: directory.appendingPathComponent("\(batch.id.uuidString).json"), options: .atomic)
    }

    static func remove(_ id: UUID, directory: URL = recordsDirectory) throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent("\(id.uuidString).json"))
    }

    static func pending(directory: URL = recordsDirectory) throws -> [DeletionBatch] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try urls.filter { $0.pathExtension == "json" }.map {
            try JSONDecoder().decode(DeletionBatch.self, from: Data(contentsOf: $0))
        }.sorted { $0.date > $1.date }
    }

    static func completeRecovery(_ batch: DeletionBatch, restored: Set<String>, directory: URL = recordsDirectory) throws {
        var remaining = batch
        remaining.moves.removeAll { restored.contains($0.original.path) }
        if remaining.moves.isEmpty { try remove(batch.id, directory: directory) }
        else { try save(remaining, directory: directory) }
    }
}
