import Foundation

/// One terminal result across cancellation, timeout, and an arbitrary callback.
/// Cancellation before continuation/request registration is retained, not lost.
final class CancellableRequest<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var result: Result<Value, Error>?
    private var cancelAction: (() -> Void)?
    private var shouldCancel = false
    private var timer: DispatchWorkItem?

    var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return result != nil }

    func install(_ continuation: CheckedContinuation<Value, Error>) {
        lock.lock()
        if let result { lock.unlock(); continuation.resume(with: result) }
        else { self.continuation = continuation; lock.unlock() }
    }
    func onCancel(_ action: @escaping () -> Void) {
        lock.lock()
        let cancelNow = shouldCancel
        if result == nil { cancelAction = action }
        lock.unlock()
        if cancelNow { action() }
    }
    func deadline(after seconds: TimeInterval, error: Error) {
        let work = DispatchWorkItem { [weak self] in self?.finish(.failure(error), cancelUnderlying: true) }
        lock.lock()
        if result != nil { lock.unlock(); return }
        timer = work
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
    }
    func cancel() { finish(.failure(CancellationError()), cancelUnderlying: true) }
    func finish(_ result: Result<Value, Error>, cancelUnderlying: Bool = false) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        shouldCancel = cancelUnderlying
        let continuation = self.continuation, action = cancelUnderlying ? cancelAction : nil
        self.continuation = nil; cancelAction = nil
        timer?.cancel(); timer = nil
        lock.unlock()
        action?()
        continuation?.resume(with: result)
    }
}

enum ImageLoadError: LocalizedError {
    case timeout, helperMissing, failed(String)
    var errorDescription: String? {
        switch self {
        case .timeout: return "The photo took too long to load. Check the drive or connection and try again."
        case .helperMissing: return "The image loader is missing. Reinstall or rebuild Lumen."
        case .failed(let message): return message
        }
    }
}

/// The watchdog resumes the caller immediately; it never waits on a wedged
/// process or a pipe. Used only for small helper replies (image bytes use files).
enum BoundedProcess {
    static func run(executable: URL, arguments: [String], timeout: TimeInterval) async throws -> Data {
        let request = CancellableRequest<Data>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                request.install(continuation)
                request.deadline(after: timeout, error: ImageLoadError.timeout)
                DispatchQueue.global(qos: .userInitiated).async {
                    guard !request.isFinished else { return }
                    let process = Process(), output = Pipe()
                    process.executableURL = executable; process.arguments = arguments
                    process.standardOutput = output
                    process.standardError = FileHandle.nullDevice
                    process.standardInput = FileHandle.nullDevice
                    let stop = {
                        if process.isRunning {
                            process.terminate()
                            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                            }
                        }
                    }
                    request.onCancel(stop)
                    process.terminationHandler = { finished in
                        defer { try? output.fileHandleForReading.close() }
                        guard !request.isFinished else { return }
                        let data = output.fileHandleForReading.readDataToEndOfFile()
                        if finished.terminationStatus == 0 { request.finish(.success(data)) }
                        else { request.finish(.failure(ImageLoadError.failed("The photo could not be decoded (damaged, unavailable, or unsupported)."))) }
                    }
                    do {
                        try process.run()
                        if request.isFinished { stop() }
                    } catch { request.finish(.failure(error)) }
                }
            }
        } onCancel: { request.cancel() }
    }
}
