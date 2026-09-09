import AppKit

/// Foreground decodes run in killable processes. A cancelled NAS read never
/// occupies the queue for the next photo and cannot terminate the UI process.
final class FullImageLoader: @unchecked Sendable {
    static let shared = FullImageLoader()
    final class Loaded: NSObject {
        let image: NSImage
        let originalSize: CGSize
        let actualPixels: Bool
        init(image: NSImage, originalSize: CGSize, actualPixels: Bool) {
            self.image = image; self.originalSize = originalSize; self.actualPixels = actualPixels
        }
    }
    private let cache = NSCache<NSString, Loaded>()
    private let lock = NSLock()
    private var generation = 0
    private var prefetchTasks: [Task<Void, Never>] = []
    private init() { cache.totalCostLimit = 160 * 1024 * 1024 }
    func clear() {
        lock.lock(); generation += 1; prefetchTasks.forEach { $0.cancel() }; cache.removeAllObjects(); lock.unlock()
    }
    private var currentGeneration: Int { lock.lock(); defer { lock.unlock() }; return generation }
    private func store(_ loaded: Loaded, key: NSString, cost: Int, generation: Int) {
        lock.lock(); defer { lock.unlock() }
        if self.generation == generation, cost <= 160 * 1024 * 1024 { cache.setObject(loaded, forKey: key, cost: cost) }
    }

    func load(for url: URL, mtime: TimeInterval = 0, actualPixels: Bool = false) async throws -> Loaded {
        try Task.checkCancellation()
        let generation = currentGeneration
        let key = "\(url.absoluteString)|\(mtime)|\(actualPixels)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let loaded: Loaded
        if url.scheme == Photo.assetScheme {
            guard let image = await PhotosImageLoader.shared.fullImage(for: url, maxPixel: actualPixels ? 0 : 4096) else {
                try Task.checkCancellation()
                throw ImageLoadError.failed("The Photos image could not be downloaded. Check iCloud and try again.")
            }
            try Task.checkCancellation()
            let original = PhotosImageLoader.shared.phAsset(for: url)
            loaded = Loaded(image: image, originalSize: original.map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) } ?? image.size,
                            actualPixels: actualPixels)
        } else {
            guard let helper = ImageHelper.executableURL() else { throw ImageLoadError.helperMissing }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lumen-image-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let output = folder.appendingPathComponent("image.png")
            let data = try await BoundedProcess.run(executable: helper,
                arguments: [url.path, output.path, actualPixels ? "0" : "4096"], timeout: 30)
            let reply = try JSONDecoder().decode(ImageHelperReply.self, from: data)
            if let error = reply.error { throw ImageLoadError.failed(error) }
            guard let image = NSImage(contentsOf: output) else { throw ImageLoadError.failed("The decoded preview could not be opened.") }
            // Materialize before deleting the temporary backing file.
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw ImageLoadError.failed("The decoded preview is invalid.")
            }
            let bitmap = NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
            loaded = Loaded(image: bitmap, originalSize: CGSize(width: reply.originalWidth, height: reply.originalHeight),
                            actualPixels: actualPixels || max(reply.originalWidth, reply.originalHeight) <= 4096)
        }
        try Task.checkCancellation()
        let cost = Int(loaded.image.size.width * loaded.image.size.height) * 4
        store(loaded, key: key, cost: cost, generation: generation)
        return loaded
    }

    func metadata(for url: URL) async throws -> ImageMetadata {
        guard let helper = ImageHelper.executableURL() else { throw ImageLoadError.helperMissing }
        let data = try await BoundedProcess.run(executable: helper, arguments: ["--metadata", url.path], timeout: 20)
        return try JSONDecoder().decode(ImageMetadata.self, from: data)
    }

    func image(for url: URL) async -> NSImage? { try? await load(for: url).image }

    func prefetch(_ photos: [Photo]) {
        lock.lock()
        prefetchTasks.forEach { $0.cancel() }
        prefetchTasks = photos.prefix(2).map { photo in
            Task(priority: .utility) { _ = try? await self.load(for: photo.url, mtime: photo.cacheMtime) }
        }
        lock.unlock()
    }
}
