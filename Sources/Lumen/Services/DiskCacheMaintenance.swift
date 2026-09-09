import Foundation
import Darwin

/// A lock outside the cache directory is shared by the UI process and helpers.
/// Clearing rotates an epoch, so already-running decoders can't recreate the
/// discarded generation after the user clears storage.
enum DiskCacheMaintenance {
    struct Usage { var bytes: Int64; var files: Int }
    static func epoch(in directory: URL) -> String {
        (try? String(contentsOf: directory.deletingLastPathComponent().appendingPathComponent("thumbnail-epoch"), encoding: .utf8)) ?? "initial"
    }
    static func locked<T>(directory: URL, _ body: () throws -> T) throws -> T {
        let parent = directory.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let fd = open(parent.appendingPathComponent("thumbnail-maintenance.lock").path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
    static func write(_ data: Data, to destination: URL, directory: URL, expectedEpoch: String) throws -> Bool {
        try locked(directory: directory) {
            guard epoch(in: directory) == expectedEpoch else { return false }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            return true
        }
    }
    static func clear(directory: URL) throws {
        let abandoned = directory.deletingLastPathComponent().appendingPathComponent(".old-thumbnails-\(UUID().uuidString)")
        try locked(directory: directory) {
            try UUID().uuidString.write(to: directory.deletingLastPathComponent().appendingPathComponent("thumbnail-epoch"), atomically: true, encoding: .utf8)
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.moveItem(at: directory, to: abandoned)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if FileManager.default.fileExists(atPath: abandoned.path) { try FileManager.default.removeItem(at: abandoned) }
    }
    static func trim(directory: URL, maximumBytes: Int64) throws -> Usage {
        try locked(directory: directory) {
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]) else {
                return Usage(bytes: 0, files: 0)
            }
            var files: [(URL, Int64, Date)] = []
            var total: Int64 = 0
            for case let url as URL in enumerator {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard values.isRegularFile == true else { continue }
                let bytes = Int64(values.fileSize ?? 0)
                files.append((url, bytes, values.contentModificationDate ?? .distantPast)); total += bytes
            }
            var count = files.count
            if maximumBytes >= 0, total > maximumBytes {
                for (url, bytes, _) in files.sorted(by: { $0.2 < $1.2 }) where total > maximumBytes {
                    try fm.removeItem(at: url); total -= bytes; count -= 1
                }
            }
            return Usage(bytes: total, files: count)
        }
    }
}
