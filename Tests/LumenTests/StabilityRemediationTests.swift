import Foundation
import GRDB
@testable import LumenKit

func stabilityRemediationTests() {
    test("undoFavoritePreservesLaterTagAndRating") {
        let store = MetadataStore(queue: try AppDatabase.inMemoryQueue())
        let id = store.update(paths: ["/a"], logAs: (.favorite, "Favorite")) { $0.favorite = true }!
        store.update("/a") { $0.tags = ["trip"]; $0.rating = 4 }
        checkEqual(store.undoOperation(id), ["/a"])
        checkEqual(store.meta(for: "/a").tags, ["trip"])
        checkEqual(store.meta(for: "/a").rating, 4)
        check(!store.meta(for: "/a").favorite)
    }
    test("conflictingUndoIsAtomicAcrossPhotos") {
        let store = MetadataStore(queue: try AppDatabase.inMemoryQueue())
        let id = store.update(paths: ["/a", "/b"], logAs: (.rating, "Rate")) { $0.rating = 3 }!
        store.update("/b") { $0.rating = 5 }
        check(store.undoOperation(id).isEmpty)
        checkEqual(store.meta(for: "/a").rating, 3)
        checkEqual(store.meta(for: "/b").rating, 5)
        checkNotNil(store.lastUndoError)
        check(store.canUndo(id))
    }
    test("undoTagPreservesUnrelatedLaterTags") {
        let store = MetadataStore(queue: try AppDatabase.inMemoryQueue())
        let id = store.update(paths: ["/a"], logAs: (.tag, "Tag")) { $0.tags = ["trip"] }!
        store.update("/a") { $0.tags.append("family") }
        store.undoOperation(id)
        checkEqual(store.meta(for: "/a").tags, ["family"])
    }
    test("largeHistoryDoesNotOfferUnavailableUndo") {
        let store = MetadataStore(queue: try AppDatabase.inMemoryQueue())
        let id = store.update(paths: (0..<5001).map { "/\($0)" }, logAs: (.rating, "Rate")) { $0.rating = 4 }!
        check(!store.canUndo(id))
        checkEqual(store.recentOperations().first?.canRevert, false)
    }
    test("renameInvalidatesOldPathUndoAndHandlesUnicodePercent") {
        let queue = try AppDatabase.inMemoryQueue()
        let store = MetadataStore(queue: queue)
        let id = store.update(paths: ["/사진%_/a"], logAs: (.favorite, "Favorite")) { $0.favorite = true }!
        store.update("/사진XY/a") { $0.rating = 5 }
        store.renamePrefix(from: "/사진%_/", to: "/trip/")
        let reopened = MetadataStore(queue: queue)
        check(reopened.meta(for: "/trip/a").favorite)
        checkEqual(reopened.meta(for: "/사진XY/a").rating, 5)
        check(!reopened.canUndo(id))
    }
    test("failedWritesLeaveEveryMirrorUnchanged") {
        let dir = try Fixtures.tempDir("ReadonlyMetadata")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("db.sqlite").path
        let disk = try DatabaseQueue(path: path)
        try AppDatabase.migrate(disk)
        let setup = MetadataStore(queue: disk)
        setup.update("/a") { $0.rating = 2 }
        let album = setup.addAlbum(named: "Keep")
        setup.addToAlbum(album.id, paths: ["/a"])
        var config = Configuration(); config.readonly = true
        let store = MetadataStore(queue: try DatabaseQueue(path: path, configuration: config))
        store.update("/a") { $0.rating = 5 }
        checkEqual(store.meta(for: "/a").rating, 2)
        store.update(paths: ["/a"], logAs: (.favorite, "Favorite")) { $0.favorite = true }
        check(!store.meta(for: "/a").favorite)
        store.renameAlbum(album.id, to: "Lost")
        store.removeFromAlbum(album.id, paths: ["/a"])
        store.forget(paths: ["/a"])
        checkEqual(store.albums.first?.name, "Keep")
        checkEqual(store.albums.first?.photoPaths, ["/a"])
        checkEqual(store.meta(for: "/a").rating, 2)
        checkNotNil(store.storageError)
    }
    test("corruptDatabaseBlocksEphemeralMetadataWrites") {
        let dir = try Fixtures.tempDir("CorruptDatabase")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("db.sqlite")
        try Data("not sqlite".utf8).write(to: file)
        let database = AppDatabase(fileURL: file)
        let store = MetadataStore(database: database)
        checkNotNil(database.openingError)
        check(!store.update("/a") { $0.favorite = true })
        check(store.meta(for: "/a").isEmpty)
        checkEqual(try Data(contentsOf: file), Data("not sqlite".utf8))
    }
    test("backupIncludesCommittedMetadataAndRestoresCorruption") {
        let dir = try Fixtures.tempDir("BackupRestore")
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try AppDatabase.inMemoryQueue()
        let store = MetadataStore(queue: source)
        store.update("/a") { $0.tags = ["safe"]; $0.rating = 5 }
        store.registerImport(paths: ["/a"], at: Date(timeIntervalSince1970: 100))
        store.setReview(.hold, paths: ["/a"])
        let backup = dir.appendingPathComponent("backup.sqlite")
        try MetadataBackup.create(from: source, to: backup)
        let target = dir.appendingPathComponent("broken.sqlite")
        try Data("broken".utf8).write(to: target)
        let owner = AppDatabase(fileURL: target)
        try owner.restore(from: backup)
        checkNil(owner.openingError)
        let reopened = MetadataStore(database: owner)
        checkEqual(reopened.meta(for: "/a").rating, 5)
        checkEqual(reopened.meta(for: "/a").tags, ["safe"])
        checkEqual(reopened.catalog["/a"]?.reviewState, .hold)
        checkEqual(reopened.catalog["/a"]?.importedAt, Date(timeIntervalSince1970: 100))
        let archives = try FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("Recovery"), includingPropertiesForKeys: nil)
        checkEqual(try Data(contentsOf: archives[0].appendingPathComponent("broken.sqlite")), Data("broken".utf8))
    }
    test("invalidBackupLeavesLiveDatabaseUntouched") {
        let dir = try Fixtures.tempDir("BadBackup")
        defer { try? FileManager.default.removeItem(at: dir) }
        let owner = AppDatabase(fileURL: dir.appendingPathComponent("db.sqlite"))
        MetadataStore(database: owner).update("/a") { $0.rating = 5 }
        let bad = dir.appendingPathComponent("bad.sqlite")
        try Data("bad".utf8).write(to: bad)
        do { try owner.restore(from: bad); check(false, "invalid backup accepted") } catch {}
        checkEqual(MetadataStore(database: owner).meta(for: "/a").rating, 5)
    }
    test("failedMoveWithoutLibraryRootKeepsOriginalBytes") {
        let dir = try Fixtures.tempDir("SafeDeleteFail")
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("a.jpg")
        let data = Data("irreplaceable photo".utf8)
        try data.write(to: original)
        var batch = DeletionBatch()
        batch.photos = [Photo(url: original, byteSize: Int64(data.count), creationDate: nil, modificationDate: nil)]
        let result = try SafeDeletionService.move(batch, roots: [], journal: dir.appendingPathComponent("journal")) { _, _ in
            throw CocoaError(.fileWriteNoPermission)
        }
        check(result.succeeded.isEmpty)
        checkEqual(try Data(contentsOf: original), data)
    }
    test("journalFailurePreventsAllFileMoves") {
        let dir = try Fixtures.tempDir("SafeDeleteJournal")
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("a.jpg")
        try Data("photo".utf8).write(to: original)
        var batch = DeletionBatch()
        batch.photos = [Photo(url: original, byteSize: 5, creationDate: nil, modificationDate: nil)]
        var called = false
        do {
            _ = try SafeDeletionService.move(batch, roots: [], journal: original) { _, _ in called = true }
            check(false, "journal error ignored")
        } catch {}
        check(!called)
        checkEqual(try Data(contentsOf: original), Data("photo".utf8))
    }
    test("deletedPhotosAndMetadataRecoverAfterJournalReload") {
        let dir = try Fixtures.tempDir("SafeDeleteRestore")
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("a.jpg")
        let bytes = Data("photo".utf8)
        try bytes.write(to: original)
        let journal = dir.appendingPathComponent("journal")
        let store = MetadataStore(queue: try AppDatabase.inMemoryQueue())
        store.update(original.path) { $0.rating = 4; $0.tags = ["trip"] }
        let album = store.addAlbum(named: "Travel")
        store.addToAlbum(album.id, paths: [original.path])
        var batch = DeletionBatch()
        batch.photos = [Photo(url: original, byteSize: 5, creationDate: nil, modificationDate: nil)]
        batch.metas = [original.path: store.meta(for: original.path)]
        batch.albumMemberships = [album.id: [original.path]]
        batch.albumNames = [album.id: album.name]
        _ = try SafeDeletionService.move(batch, roots: [], journal: journal)
        store.forget(paths: [original.path])
        let reloaded = try SafeDeletionService.pending(directory: journal)[0]
        let result = SafeDeletionService.restore(reloaded, journal: journal)
        checkEqual(try Data(contentsOf: original), bytes)
        check(store.restoreDeleted(reloaded, paths: result.succeeded))
        checkEqual(store.meta(for: original.path).rating, 4)
        checkEqual(store.albums.first?.photoPaths, [original.path])
        try SafeDeletionService.completeRecovery(reloaded, restored: result.succeeded, directory: journal)
        check(try SafeDeletionService.pending(directory: journal).isEmpty)
    }
    test("recoveryNeverOverwritesReplacementPhoto") {
        let dir = try Fixtures.tempDir("RecoveryCollision")
        defer { try? FileManager.default.removeItem(at: dir) }
        let original = dir.appendingPathComponent("a.jpg")
        try Data("original".utf8).write(to: original)
        var batch = DeletionBatch()
        batch.photos = [Photo(url: original, byteSize: 8, creationDate: nil, modificationDate: nil)]
        let moved = try SafeDeletionService.move(batch, roots: [], journal: dir.appendingPathComponent("journal"))
        try Data("replacement".utf8).write(to: original)
        let result = SafeDeletionService.restore(moved.batch, journal: dir.appendingPathComponent("journal"))
        check(result.succeeded.isEmpty)
        checkEqual(try Data(contentsOf: original), Data("replacement".utf8))
        checkEqual(try Data(contentsOf: moved.batch.moves[0].staged), Data("original".utf8))
    }
}
