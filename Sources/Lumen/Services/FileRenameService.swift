import Foundation
import Darwin

/// A small write-ahead journal makes a completed file rename distinguishable
/// from an uncommitted metadata remap after interruption or a full disk.
enum FileRenameService {
    struct Move: Codable, Sendable {
        var from: URL
        var to: URL
        var identity: String?
    }
    struct Plan: Codable, Identifiable, Sendable {
        var id = UUID()
        var folder = false
        var moves: [Move]
    }
    struct Result {
        var plan: Plan
        var pairs: [(from: String, to: String)]
        var failed: Int
    }
    static var directory: URL { AppDirectories.lumenSupport().appendingPathComponent("Pending Renames") }

    static func identity(_ url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return "\(info.st_dev):\(info.st_ino)"
    }
    static func save(_ plan: Plan, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(plan).write(to: directory.appendingPathComponent("\(plan.id.uuidString).json"), options: .atomic)
    }
    static func run(_ proposed: Plan, journal: URL = directory) throws -> Result {
        var plan = proposed
        for index in plan.moves.indices { plan.moves[index].identity = identity(plan.moves[index].from) }
        try save(plan, in: journal)
        var result = Result(plan: plan, pairs: [], failed: 0)
        for move in plan.moves {
            do {
                guard let expected = move.identity, identity(move.from) == expected,
                      !FileManager.default.fileExists(atPath: move.to.path) else { throw CocoaError(.fileWriteFileExists) }
                try FileManager.default.moveItem(at: move.from, to: move.to)
                result.pairs.append((move.from.path, move.to.path))
            } catch { result.failed += 1 }
        }
        return result
    }
    static func completed(_ plan: Plan) throws -> [(from: String, to: String)] {
        try plan.moves.compactMap { move in
            if let expected = move.identity, identity(move.to) == expected, identity(move.from) == nil {
                return (move.from.path, move.to.path)
            }
            if identity(move.from) == move.identity, move.identity != nil { return nil }
            throw CocoaError(.fileReadNoSuchFile) // disconnected or replaced, never guess
        }
    }
    static func remove(_ plan: Plan, journal: URL = directory) throws {
        try FileManager.default.removeItem(at: journal.appendingPathComponent("\(plan.id.uuidString).json"))
    }
    static func pending(journal: URL = directory) throws -> [Plan] {
        guard FileManager.default.fileExists(atPath: journal.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { try JSONDecoder().decode(Plan.self, from: Data(contentsOf: $0)) }
    }
}
