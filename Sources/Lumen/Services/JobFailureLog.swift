import Foundation

/// One photo a background job could not process.
struct JobFailure: Codable, Sendable, Hashable, Identifiable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case metadata
        case thumbnail

        var label: String {
            switch self {
            case .metadata: return "Metadata"
            case .thumbnail: return "Thumbnails"
            }
        }
    }

    var kind: Kind
    var path: String
    /// Short, user-facing cause ("unreadable", "not in iCloud yet", …).
    var reason: String
    var date: Date

    var id: String { "\(kind.rawValue)|\(path)" }
    var filename: String { (path as NSString).lastPathComponent }
    var folder: String { ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent }
}

/// Full retry membership is retained; only the visible detail list is capped.
final class JobFailureLog: @unchecked Sendable {
    static let shared = JobFailureLog()
    static let maxPerKind = 300
    static var directoryOverride: URL?

    struct Progress: Codable, Sendable, Equatable {
        enum State: String, Codable { case running, completed, interrupted }
        var id = UUID()
        var total: Int
        var processed = 0
        var succeeded = 0
        var failed = 0
        var state: State = .running
        var updated = Date()
        var summary: String {
            "\(processed.formatted()) of \(total.formatted()) · \(succeeded.formatted()) succeeded · \(failed.formatted()) failed" + (state == .interrupted ? " · interrupted" : "")
        }
    }
    private struct Persisted: Codable {
        var version = 2
        var failures: [JobFailure]
        var progress: [String: Progress]
    }
    private let lock = NSLock()
    private var pending: [String: JobFailure] = [:]
    private var sample: [JobFailure] = []
    private var counts: [JobFailure.Kind: Int] = [:]
    private var progress: [String: Progress] = [:]
    private var dirty = false
    private var saving = false
    private var saveError: String?
    private let fileURL: URL
    private let saveQueue = DispatchQueue(label: "lumen.jobfailures.save")

    private convenience init() { self.init(loading: true) }
    init(loading: Bool) {
        fileURL = (Self.directoryOverride ?? AppDirectories.lumenSupport()).appendingPathComponent("job-failures.json")
        guard loading, let data = try? Data(contentsOf: fileURL) else { return }
        let decoded: [JobFailure]
        if let stored = try? JSONDecoder().decode(Persisted.self, from: data) {
            decoded = stored.failures
            progress = stored.progress.mapValues { value in
                var copy = value
                if copy.state == .running { copy.state = .interrupted }
                return copy
            }
        } else { decoded = (try? JSONDecoder().decode([JobFailure].self, from: data)) ?? [] }
        pending = Dictionary(decoded.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        sample = Self.merged([], adding: decoded, maxPerKind: Self.maxPerKind)
        for entry in pending.values { counts[entry.kind, default: 0] += 1 }
    }

    func all() -> [JobFailure] { lock.lock(); defer { lock.unlock() }; return Array(pending.values) }
    func all(kind: JobFailure.Kind) -> [JobFailure] { all().filter { $0.kind == kind } }
    func count(kind: JobFailure.Kind) -> Int { all(kind: kind).count }
    func pendingPaths(kind: JobFailure.Kind) -> Set<String> { Set(all(kind: kind).map(\.path)) }
    func snapshot() -> (sample: [JobFailure], counts: [JobFailure.Kind: Int], progress: [String: Progress], error: String?) {
        lock.lock(); defer { lock.unlock() }
        return (sample, counts, progress, saveError)
    }

    @discardableResult
    func begin(_ kind: JobFailure.Kind, total: Int) -> UUID {
        lock.lock()
        var run = Progress(total: max(0, total))
        if total == 0 { run.state = .completed }
        progress[kind.rawValue] = run; dirty = true
        lock.unlock(); scheduleSave()
        return run.id
    }
    func interrupt(_ kind: JobFailure.Kind) {
        lock.lock()
        guard var run = progress[kind.rawValue], run.state == .running else { lock.unlock(); return }
        run.state = .interrupted; run.updated = Date()
        progress[kind.rawValue] = run; dirty = true
        lock.unlock(); scheduleSave()
    }
    func outcome(_ kind: JobFailure.Kind, run: UUID, succeeded: Bool) {
        lock.lock()
        guard var value = progress[kind.rawValue], value.id == run, value.processed < value.total else { lock.unlock(); return }
        value.processed += 1
        if succeeded { value.succeeded += 1 } else { value.failed += 1 }
        if value.processed == value.total { value.state = .completed }
        value.updated = Date(); progress[kind.rawValue] = value; dirty = true
        lock.unlock(); scheduleSave()
    }
    func record(kind: JobFailure.Kind, path: String, reason: String, date: Date = Date()) {
        record([JobFailure(kind: kind, path: path, reason: reason, date: date)])
    }
    func record(_ new: [JobFailure]) {
        lock.lock()
        for failure in new {
            if let old = pending[failure.id], old.date > failure.date { continue }
            if pending[failure.id] == nil { counts[failure.kind, default: 0] += 1 }
            pending[failure.id] = failure
        }
        sample = Self.merged(sample, adding: new, maxPerKind: Self.maxPerKind)
        dirty = true; lock.unlock(); scheduleSave()
    }
    func clear(kind: JobFailure.Kind, paths: Set<String>? = nil) {
        lock.lock()
        let keys = paths.map { $0.map { "\(kind.rawValue)|\($0)" } }
            ?? pending.values.filter { $0.kind == kind }.map(\.id)
        var changed = false
        for key in keys {
            if pending.removeValue(forKey: key) != nil { counts[kind, default: 0] -= 1; changed = true }
        }
        guard changed else { lock.unlock(); return }
        sample.removeAll { pending[$0.id] == nil }
        if sample.count < Self.maxPerKind {
            sample = Self.merged(sample, adding: Array(pending.values.prefix(Self.maxPerKind * 2)), maxPerKind: Self.maxPerKind)
        }
        dirty = true; lock.unlock(); scheduleSave()
    }

    static func merged(_ existing: [JobFailure], adding new: [JobFailure],
                       maxPerKind: Int) -> [JobFailure] {
        var byID: [String: JobFailure] = [:]
        for failure in existing + new {
            // `existing + new` puts new last, so a later duplicate overwrites —
            // but only if it is genuinely newer, so an out-of-order worker
            // can't replace a fresher reason with a stale one.
            if let seen = byID[failure.id], seen.date > failure.date { continue }
            byID[failure.id] = failure
        }
        var out: [JobFailure] = []
        for kind in JobFailure.Kind.allCases {
            let ofKind = byID.values.filter { $0.kind == kind }
                // Newest first, then by path so the order is stable for equal
                // timestamps (a whole chunk fails within the same millisecond).
                .sorted { $0.date == $1.date ? $0.path < $1.path : $0.date > $1.date }
            out.append(contentsOf: ofKind.prefix(max(0, maxPerKind)))
        }
        return out
    }

    private func scheduleSave() {
        lock.lock()
        guard !saving else { lock.unlock(); return }
        saving = true; lock.unlock()
        saveQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.saveNow() }
    }
    private func saveNow() {
        lock.lock()
        saving = false
        guard dirty else { lock.unlock(); return }
        dirty = false
        let snapshot = Persisted(failures: Array(pending.values), progress: progress)
        lock.unlock()
        do {
            if snapshot.failures.isEmpty && snapshot.progress.isEmpty {
                if FileManager.default.fileExists(atPath: fileURL.path) { try FileManager.default.removeItem(at: fileURL) }
            } else {
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: fileURL, options: .atomic)
            }
            lock.lock(); saveError = nil; lock.unlock()
        } catch {
            lock.lock(); saveError = error.localizedDescription; dirty = true; lock.unlock()
        }
    }
    func flushForTesting() { saveQueue.sync { saveNow() } }
}
