import Foundation
import Observation
import GRDB
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import LumenKit

private final class StabilityResult<T>: @unchecked Sendable {
    var result: Result<T, Error>?
    let done = DispatchSemaphore(value: 0)
}
private func awaitStability<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
    let state = StabilityResult<T>()
    Task.detached {
        do { state.result = .success(try await body()) } catch { state.result = .failure(error) }
        state.done.signal()
    }
    guard state.done.wait(timeout: .now() + 8) == .success, let result = state.result else {
        throw ImageLoadError.timeout
    }
    return try result.get()
}

func stabilityIntegrationTests() {
    test("cachedLibraryCountRemainsObservableAfterCacheHit") {
        try MainActor.assumeIsolated {
            let store = MetadataStore(queue: try AppDatabase.inMemoryQueue())
            let model = AppModel(store: store, restoreState: false)
            _ = model.totalCount // warm the derived cache
            let changed = DispatchSemaphore(value: 0)
            withObservationTracking { _ = model.totalCount } onChange: { changed.signal() }
            model.installPhotoSnapshot([Fixtures.photo("new.jpg")])
            check(changed.wait(timeout: .now()) == .success, "a cache hit must retain its version dependency")
            checkEqual(model.totalCount, 1)
        }
    }
    test("viewerChromeStaysVisibleWhileMenuIsOpen") {
        let now = Date(), old = now.addingTimeInterval(-20)
        check(!ViewerChromePolicy.shouldHide(now: now, lastInteraction: old, overControls: false, menuDepth: 1))
        check(ViewerChromePolicy.shouldHide(now: now, lastInteraction: old, overControls: false, menuDepth: 0))
        check(!ViewerChromePolicy.shouldHide(now: now, lastInteraction: old, overControls: true, menuDepth: 0))
    }
    test("captureDateSortAt100kHasBoundedPreparationCost") {
        let photos = (0..<100_000).map { index in
            Photo(url: URL(filePath: "/synthetic/\(index).jpg", directoryHint: .notDirectory),
                  byteSize: 1, creationDate: Date(timeIntervalSince1970: Double(index)), modificationDate: nil)
        }
        let start = Date()
        let sorted = PhotoTimeline.sorted(photos, order: .dateNewest, exif: [:])
        let elapsed = -start.timeIntervalSinceNow
        checkEqual(sorted.first?.filename, "99999.jpg")
        checkEqual(sorted.last?.filename, "0.jpg")
        checkEqual(sorted.count, 100_000)
        print("      · capture-date sort 100k: \(Int(elapsed * 1000))ms")
        check(elapsed < 10, "unexpectedly slow 100k date sort")
    }
    test("boundedProcessTimesOutAndNextRequestStillCompletes") {
        let start = Date()
        do {
            _ = try awaitStability { try await BoundedProcess.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], timeout: 0.1) }
            check(false, "sleep was not timed out")
        } catch {}
        check(-start.timeIntervalSinceNow < 2, "timeout should not wait for the child")
        let data = try awaitStability { try await BoundedProcess.run(executable: URL(fileURLWithPath: "/bin/echo"), arguments: ["ready"], timeout: 2) }
        checkEqual(String(decoding: data, as: UTF8.self), "ready\n")
    }
    test("boundedProcessCancellationReleasesCallerPromptly") {
        let start = Date()
        let cancelled = try awaitStability { () async throws -> Bool in
            let task = Task { try await BoundedProcess.run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], timeout: 5) }
            try await Task.sleep(for: .milliseconds(40))
            task.cancel()
            do { _ = try await task.value; return false } catch is CancellationError { return true }
        }
        check(cancelled)
        check(-start.timeIntervalSinceNow < 2)
    }
    test("cancellationBeforeContinuationRegistrationIsNotLost") {
        let gate = CancellableRequest<Int>()
        gate.cancel()
        let cancelled = try awaitStability { () async throws -> Bool in
            do {
                let _: Int = try await withCheckedThrowingContinuation { gate.install($0); gate.finish(.success(42)) }
                return false
            } catch is CancellationError { return true }
        }
        check(cancelled)
    }
    test("imageHelperRejectsCorruptInputAndDecodesValidInput") {
        let dir = try Fixtures.tempDir("ImageWorker")
        defer { try? FileManager.default.removeItem(at: dir) }
        let invalid = try Fixtures.write(dir, "bad.jpg", Data("broken".utf8))
        checkNotNil(ImageHelper.decode(source: invalid.url, destination: dir.appendingPathComponent("bad.png"), maxPixel: 32).error)
        let context = CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 480,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let input = dir.appendingPathComponent("source.png")
        let writer = CGImageDestinationCreateWithURL(input as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        check(CGImageDestinationFinalize(writer))
        let output = dir.appendingPathComponent("preview.png")
        let preview = ImageHelper.decode(source: input, destination: output, maxPixel: 30)
        checkNil(preview.error)
        checkEqual(preview.originalWidth, 120)
        let previewSource = CGImageSourceCreateWithURL(output as CFURL, nil)!
        let previewImage = CGImageSourceCreateImageAtIndex(previewSource, 0, nil)!
        checkEqual(previewImage.width, 30)
        let original = dir.appendingPathComponent("original.png")
        checkNil(ImageHelper.decode(source: input, destination: original, maxPixel: 0).error)
        let originalSource = CGImageSourceCreateWithURL(original as CFURL, nil)!
        checkEqual(CGImageSourceCreateImageAtIndex(originalSource, 0, nil)!.width, 120)
    }
    test("allFailuresRemainRetryableBeyondDisplayLimit") {
        let dir = try Fixtures.tempDir("FullRetrySet")
        JobFailureLog.directoryOverride = dir
        defer { JobFailureLog.directoryOverride = nil; try? FileManager.default.removeItem(at: dir) }
        let log = JobFailureLog(loading: false)
        let failures = (0..<1000).map { JobFailure(kind: .metadata, path: "/\($0).jpg", reason: "offline", date: Date()) }
        log.record(failures)
        log.flushForTesting()
        let reloaded = JobFailureLog(loading: true)
        checkEqual(reloaded.pendingPaths(kind: .metadata).count, 1000)
        checkEqual(reloaded.snapshot().sample.count, 300)
        checkEqual(reloaded.snapshot().counts[.metadata], 1000)
        reloaded.clear(kind: .metadata, paths: ["/0.jpg"])
        checkEqual(reloaded.pendingPaths(kind: .metadata).count, 999)
        reloaded.flushForTesting()
    }
    test("jobTotalsPersistAndUnfinishedPassBecomesInterrupted") {
        let dir = try Fixtures.tempDir("JobTotals")
        JobFailureLog.directoryOverride = dir
        defer { JobFailureLog.directoryOverride = nil; try? FileManager.default.removeItem(at: dir) }
        let log = JobFailureLog(loading: false)
        let old = log.begin(.metadata, total: 20)
        let active = log.begin(.metadata, total: 10)
        log.outcome(.metadata, run: old, succeeded: false)
        log.outcome(.metadata, run: active, succeeded: true)
        log.outcome(.metadata, run: active, succeeded: false)
        log.flushForTesting()
        let value = JobFailureLog(loading: true).snapshot().progress["metadata"]!
        checkEqual(value.processed, 2)
        checkEqual(value.succeeded, 1)
        checkEqual(value.failed, 1)
        checkEqual(value.state, .interrupted)
    }
    test("explicitCacheCancellationIsRecordedAsInterrupted") {
        let dir = try Fixtures.tempDir("JobCancelled")
        JobFailureLog.directoryOverride = dir
        defer { JobFailureLog.directoryOverride = nil; try? FileManager.default.removeItem(at: dir) }
        let log = JobFailureLog(loading: false)
        let run = log.begin(.thumbnail, total: 10)
        log.outcome(.thumbnail, run: run, succeeded: true)
        log.interrupt(.thumbnail)
        log.flushForTesting()
        let saved = JobFailureLog(loading: true).snapshot().progress["thumbnail"]!
        checkEqual(saved.state, .interrupted)
        checkEqual(saved.processed, 1)
    }
    test("updateFailuresAreNotReportedAsCurrent") {
        if case .failed = UpdateChecker.parse(data: Data(), statusCode: 503, current: "1.0", brew: false) {} else { check(false) }
        if case .failed = UpdateChecker.parse(data: Data("{}".utf8), statusCode: 200, current: "1.0", brew: false) {} else { check(false) }
        checkEqual(UpdateChecker.parse(data: Data(#"{"tag_name":"v1.0"}"#.utf8), statusCode: 200, current: "1.0", brew: false), .current)
    }
    test("cacheEpochRejectsAnOldDecoderAfterClear") {
        let dir = try Fixtures.tempDir("CacheEpoch")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("Thumbnails"), target = dir.appendingPathComponent("Thumbnails/a.jpg")
        let old = DiskCacheMaintenance.epoch(in: cache)
        check(try DiskCacheMaintenance.write(Data("old".utf8), to: target, directory: cache, expectedEpoch: old))
        try DiskCacheMaintenance.clear(directory: cache)
        check(!(try DiskCacheMaintenance.write(Data("stale".utf8), to: target, directory: cache, expectedEpoch: old)))
        check(!FileManager.default.fileExists(atPath: target.path))
        check(try DiskCacheMaintenance.write(Data("new".utf8), to: target, directory: cache,
                                             expectedEpoch: DiskCacheMaintenance.epoch(in: cache)))
    }
    test("cacheCleanupHonorsTargetWithoutTouchingOriginals") {
        let dir = try Fixtures.tempDir("CacheBudget")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = dir.appendingPathComponent("Thumbnails")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let original = try Fixtures.write(dir, "original.jpg", Data(repeating: 1, count: 100))
        for i in 0..<10 { try Data(repeating: 2, count: 100).write(to: cache.appendingPathComponent("\(i).jpg")) }
        let usage = try DiskCacheMaintenance.trim(directory: cache, maximumBytes: 300)
        check(usage.bytes <= 300)
        checkEqual(usage.files, 3)
        checkEqual(try Data(contentsOf: original.url).count, 100)
    }
    test("renameJournalIdentifiesMovesAfterRestart") {
        let dir = try Fixtures.tempDir("RenameJournal")
        defer { try? FileManager.default.removeItem(at: dir) }
        let old = try Fixtures.write(dir, "a.jpg", Data("photo".utf8))
        let target = dir.appendingPathComponent("b.jpg"), journal = dir.appendingPathComponent("journal")
        let plan = FileRenameService.Plan(moves: [.init(from: old.url, to: target)])
        _ = try FileRenameService.run(plan, journal: journal)
        let reloaded = try FileRenameService.pending(journal: journal)[0]
        let pairs = try FileRenameService.completed(reloaded)
        checkEqual(pairs.count, 1)
        checkEqual(pairs[0].to, target.path)
        try FileManager.default.moveItem(at: target, to: dir.appendingPathComponent("other.jpg"))
        try Data("replacement".utf8).write(to: target)
        do { _ = try FileRenameService.completed(reloaded); check(false, "replacement identity accepted") } catch {}
    }
    test("renameCollisionPreservesBothFiles") {
        let dir = try Fixtures.tempDir("RenameCollision")
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = try Fixtures.write(dir, "a.jpg", Data("a".utf8))
        let b = try Fixtures.write(dir, "b.jpg", Data("b".utf8))
        let result = try FileRenameService.run(.init(moves: [.init(from: a.url, to: b.url)]), journal: dir.appendingPathComponent("journal"))
        checkEqual(result.failed, 1)
        checkEqual(try Data(contentsOf: a.url), Data("a".utf8))
        checkEqual(try Data(contentsOf: b.url), Data("b".utf8))
    }
    test("sharedCollectionsIncludePhotoAssetsAndPreserveNames") {
        let file = Fixtures.photo("a.jpg")
        let asset = Photo.asset(localIdentifier: "id/L0/001", creationDate: nil, modificationDate: nil, originalFilename: "IMG_0042.HEIC")
        let combined = PhotoSources.combined(files: [file], assets: [asset], albumAssets: [asset])
        checkEqual(combined.count, 2)
        checkEqual(asset.filename, "IMG_0042.HEIC")
        checkEqual(asset.fileExtension, "heic")
        var meta = PhotoMeta(); meta.favorite = true; meta.tags = ["trip"]
        let favorites = AppModel.scopePass(combined, scope: .favorites, metaByPath: [asset.url.path: meta], duplicatePaths: [], albumPaths: nil, byFolder: [:])
        checkEqual(favorites.map(\.id), [asset.id])
        let album = AppModel.scopePass(combined, scope: .album(UUID()), metaByPath: [:], duplicatePaths: [], albumPaths: [asset.url.path], byFolder: [:])
        checkEqual(album.map(\.id), [asset.id])
    }
    test("recentImportsUseImportTimeAndMemoriesUseCaptureTime") {
        let now = Fixtures.date("2026-09-07T12:00:00Z")
        let photo = Fixtures.photo("old.jpg", date: Fixtures.date("2010-01-01T12:00:00Z"))
        let catalog = [photo.url.path: PhotoCatalogEntry(importedAt: now)]
        check(PhotoTimeline.recentlyImported(photo, catalog: catalog, now: now))
        check(!PhotoTimeline.recentlyImported(photo, catalog: [:], now: now))
        let captured = Fixtures.date("2018-09-07T12:00:00Z")
        let exif = [photo.url.path: ExifInfo(dateTaken: captured)]
        checkEqual(PhotoTimeline.captureDate(photo, exif: exif), captured)
        let memories = AppModel.scopePass([photo], scope: .onThisDay, metaByPath: [:], duplicatePaths: [], albumPaths: nil, byFolder: [:], catalog: catalog, exif: exif, now: now)
        checkEqual(memories.count, 1)
    }
    test("reviewStateSurvivesMetadataChangesAndRename") {
        let queue = try AppDatabase.inMemoryQueue(), date = Date(timeIntervalSince1970: 100)
        let store = MetadataStore(queue: queue)
        store.registerImport(paths: ["/a"], at: date)
        store.setReview(.hold, paths: ["/a"])
        store.update("/a") { $0.tags = ["trip"] }
        store.rename(from: "/a", to: "/b")
        let reloaded = MetadataStore(queue: queue)
        checkEqual(reloaded.catalog["/b"]?.reviewState, .hold)
        checkEqual(reloaded.catalog["/b"]?.importedAt, date)
        let p = Photo(url: URL(fileURLWithPath: "/b"), byteSize: 0, creationDate: nil, modificationDate: nil)
        let progress = PhotoReview.progress([p], catalog: reloaded.catalog, metadata: reloaded.items)
        checkEqual(progress.held, 1)
        checkEqual(progress.unreviewed, 0)
    }
    test("deletionRecoveryRestoresMissingReviewCatalog") {
        let store = MetadataStore(queue: try AppDatabase.inMemoryQueue())
        let date = Date(timeIntervalSince1970: 42)
        var batch = DeletionBatch()
        batch.catalog = ["/a": PhotoCatalogEntry(importedAt: date, reviewState: .hold, reviewedAt: date)]
        check(store.restoreDeleted(batch, paths: ["/a"]))
        checkEqual(store.catalog["/a"]?.reviewState, .hold)
        checkEqual(store.catalog["/a"]?.importedAt, date)
    }
    test("backupCannotReplaceItsLiveSource") {
        let dir = try Fixtures.tempDir("BackupSource")
        defer { try? FileManager.default.removeItem(at: dir) }
        let owner = AppDatabase(fileURL: dir.appendingPathComponent("db.sqlite"))
        MetadataStore(database: owner).update("/a") { $0.rating = 5 }
        do { try MetadataBackup.create(from: owner.queue, to: owner.fileURL); check(false, "live DB replace accepted") } catch {}
        checkEqual(MetadataStore(database: owner).meta(for: "/a").rating, 5)
    }
}
