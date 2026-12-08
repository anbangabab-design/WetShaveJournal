import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import WetShaveJournal

final class PhotoPhaseOneTests: XCTestCase {
    private func directory() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/wsj-p1-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private let r1 = Revision(counter: 1, deviceID: "A")
    private func photoSet(_ hash: String, revision: Revision) -> PhotoSet {
        PhotoSet(items: [hash: PhotoItemRecord(state: .active, rev: revision)],
                 cover: PhotoCoverRecord(hash: hash, rev: revision))
    }

    func testOrientedPrivateJPEGAndLocalThumbnail() async throws {
        let dir = try directory(), cache = try directory()
        let external = dir.appendingPathComponent("camera.jpg")
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 3072, height: 768, bitsPerComponent: 8,
                                          bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let dst = try XCTUnwrap(CGImageDestinationCreateWithURL(external as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dst, try XCTUnwrap(ctx.makeImage()), [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "private"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.0, kCGImagePropertyGPSLatitudeRef: "N"]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        let original = try Data(contentsOf: external)
        let storage = PhotoStorageService(dataDirectory: dir, cacheDirectory: cache)
        let hash = try storage.importPhoto(from: external)
        XCTAssertEqual(try storage.importPhoto(from: external), hash)
        XCTAssertEqual(try Data(contentsOf: external), original)
        let url = try storage.originalURL(hash: hash)
        XCTAssertTrue(storage.verifyPhoto(hash: hash))
        XCTAssertFalse(storage.verifyPhoto(hash: "../camera"))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 512)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 2048)
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        XCTAssertNil((props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment])
        let thumb = try await storage.thumbnail(hash: hash, pixels: 64)
        XCTAssertEqual(thumb.height, 64)
        XCTAssertEqual(thumb.width, 16)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.appendingPathComponent(hash + "_64.jpg").path))
        try Data("bad".utf8).write(to: url)
        XCTAssertFalse(storage.verifyPhoto(hash: hash))
        XCTAssertEqual(try storage.importPhoto(from: external), hash)
    }

    func testOfflineMergeTombstoneCoverAndEntryDedup() {
        let rb = Revision(counter: 1, deviceID: "B")
        var a = PhotoAttachments(entries: ["e": photoSet("a", revision: r1)])
        let b = PhotoAttachments(entries: ["e": photoSet("b", revision: rb)])
        XCTAssertEqual(a.merged(with: b), b.merged(with: a))
        a = a.merged(with: b)
        let removal = a.nextRevision()
        a.entries["e"]?.items["b"] = PhotoItemRecord(state: .removed, rev: removal)
        XCTAssertEqual(a.merged(with: b).entries["e"]?.effectiveCover, "a")
        a.entries["other"] = photoSet("c", revision: rb)
        a.moveEntry(from: "other", to: "e")
        XCTAssertEqual(a.activeHashes(entryIDs: ["e"]), ["a", "c"])
        a.removeEntryPhotos("e")
        XCTAssertEqual(a.merged(with: b).activeHashes(entryIDs: ["e"]), [])
    }

    func testGearLifecycleAndConcurrentGroupCreation() throws {
        let entry = JournalEntry(id: "e", date: "2026-10-01", fields: [
            JournalField(label: "剃须皂", value: "Soap A"), JournalField(label: "剃须皂", value: "Soap B")])
        var db = JournalDatabase(entries: [entry])
        let gear = GearCatalogService.gearItems(for: .soap, in: db)
        // Build the second profile independently of the parser's single primary soap.
        let src = try XCTUnwrap(gear.first)
        var dst = src
        dst.id = "target"
        dst.rawKeys = ["剃须皂|target"]
        dst.name = "Target"
        var photos = PhotoAttachments()
        XCTAssertEqual(photos.attach("one", to: src, newGroupID: "a"), "a")
        var offline = PhotoAttachments()
        _ = offline.attach("two", to: src, newGroupID: "b")
        photos = photos.merged(with: offline)
        photos.reconcile(in: db)
        XCTAssertEqual(photos.gearGroups["b"]?.binding.mergedInto, "a")
        XCTAssertEqual(photos.gearGroups["a"]?.photos.activeHashes, ["one", "two"])
        _ = photos.attach("hero", to: dst, newGroupID: "target")
        db.photoAttachments = photos
        var renamed = GearOverride.from(item: src)
        renamed.name = "New name"
        let rename = GearMutationService.planUpdateGearItem(rawKeys: src.rawKeys, category: .soap, newOverride: renamed, in: db)
        XCTAssertTrue(rename.database.photoAttachments?.gearGroups["a"]?.binding.rawKeys.contains("剃须皂|" + GearKnowledgeBase.normalizeKey("New name")) == true)
        let split = GearMutationService.planSplitRawKey(src.rawKeys[0], from: src, in: rename.database)
        XCTAssertEqual(split.database.photoAttachments?.gearGroups["a"]?.photos.activeHashes, ["one", "two"])
        var merged = try GearMutationService.planMergeGearItem(source: src, into: dst, in: db).get().database
        XCTAssertEqual(merged.photoAttachments?.gearGroups["target"]?.photos.effectiveCover, "hero")
        _ = merged.photoAttachments?.attach("later", to: dst)
        let undone = GearMutationService.planUndoLastOverrideChange(in: merged).database
        XCTAssertEqual(undone.photoAttachments?.gearGroups["target"]?.photos.activeHashes, ["hero", "later"])
        XCTAssertEqual(undone.photoAttachments?.gearGroups["a"]?.binding.state, .active)
    }

    func testCloudOrderIntegrityRetryAndStaleWriter() throws {
        let dir = try directory(), cloud = try directory()
        let repo = JournalRepository(dataDirectoryURL: dir)
        let local = PhotoStorageService(dataDirectory: dir), remote = PhotoStorageService(dataDirectory: cloud)
        let data = Data("image bytes".utf8), hash = PhotoStorageService.digest(data)
        let entry = JournalEntry(id: "e", date: "2026-10-01", fields: [])
        var db = JournalDatabase(entries: [entry])
        try repo.persist(db, createBackup: false, isReadOnlyProtected: false)
        db.photoAttachments = PhotoAttachments(entries: ["e": photoSet(hash, revision: r1)])
        try JSONEncoder().encode(db).write(to: cloud.appendingPathComponent("journal.json"))
        func sync() -> CloudSyncResult { CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloud) }
        let first = sync()
        XCTAssertEqual(first.status, .partial)
        XCTAssertEqual(first.photoSyncFailures, 1)
        // Simulate the main actor committing a snapshot taken before the background replacement.
        XCTAssertThrowsError(try repo.persist(JournalDatabase(), createBackup: false, isReadOnlyProtected: false))
        XCTAssertEqual(try repo.load()?.photoAttachments, db.photoAttachments)
        try FileManager.default.createDirectory(at: remote.directory, withIntermediateDirectories: true)
        try Data("corrupt".utf8).write(to: remote.originalURL(hash: hash))
        XCTAssertEqual(sync().status, .partial)
        try remote.storeVerified(data, hash: hash)
        XCTAssertEqual(sync().status, .synced)
        XCTAssertTrue(local.verifyPhoto(hash: hash))
        let extra = Data("arrived early".utf8), extraHash = PhotoStorageService.digest(extra)
        try remote.storeVerified(extra, hash: extraHash)
        XCTAssertEqual(sync().status, .upToDate)
        XCTAssertFalse(local.verifyPhoto(hash: extraHash))
        db.photoAttachments?.entries["e"]?.items[extraHash] = PhotoItemRecord(state: .active, rev: r1)
        try JSONEncoder().encode(db).write(to: cloud.appendingPathComponent("journal.json"))
        XCTAssertEqual(sync().status, .synced)
        XCTAssertTrue(local.verifyPhoto(hash: extraHash))
    }

    func testConcurrentLocalAndCloudWritersKeepBothEdits() async throws {
        let dir = try directory(), cloud = try directory()
        let repo = JournalRepository(dataDirectoryURL: dir)
        let base = JournalDatabase()
        try repo.persist(base, createBackup: false, isReadOnlyProtected: false)
        let remote = JournalDatabase(entries: [JournalEntry(id: "remote", date: "2026-10-01", fields: [])])
        try JSONEncoder().encode(remote).write(to: cloud.appendingPathComponent("journal.json"))
        let sync = Task.detached {
            CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloud)
        }
        var edited = base
        edited.pending = ["剃须皂|local"]
        do {
            try repo.persist(edited, createBackup: false, isReadOnlyProtected: false)
        } catch JournalPersistenceError.staleSnapshot {
            var refreshed = try XCTUnwrap(repo.load())
            refreshed.pending = edited.pending
            try repo.persist(refreshed, createBackup: false, isReadOnlyProtected: false)
        }
        let result = await sync.value
        XCTAssertEqual(result.status, .synced)
        let final = try XCTUnwrap(repo.load())
        XCTAssertEqual(final.entries.map(\.id), ["remote"])
        XCTAssertEqual(final.pending, edited.pending)
    }

    func testBlockedUploadDefersRemotePublication() throws {
        let dir = try directory(), cloud = try directory()
        let repo = JournalRepository(dataDirectoryURL: dir)
        let data = Data("pending".utf8), hash = PhotoStorageService.digest(data)
        let photo = PhotoStorageService(dataDirectory: dir)
        try photo.storeVerified(data, hash: hash)
        var db = JournalDatabase(entries: [JournalEntry(id: "e", date: "2026-10-01", fields: [])])
        db.photoAttachments = PhotoAttachments(entries: ["e": photoSet(hash, revision: r1)])
        try repo.persist(db, createBackup: false, isReadOnlyProtected: false)
        let block = cloud.appendingPathComponent("Photos")
        try Data().write(to: block)
        func sync() -> CloudSyncResult { CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloud) }
        XCTAssertEqual(sync().status, .partial)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloud.appendingPathComponent("journal.json").path))
        try FileManager.default.removeItem(at: block)
        XCTAssertEqual(sync().status, .synced)
        XCTAssertTrue(PhotoStorageService(dataDirectory: cloud).verifyPhoto(hash: hash))
    }

    func testLegacyGearPhotosAreBestEffortButSharedJournalHashStillBlocks() throws {
        let dataDir = try directory()
        let cloudDir = try directory()
        let repo = JournalRepository(dataDirectoryURL: dataDir)
        let localPhotos = PhotoStorageService(dataDirectory: dataDir)
        let cloudPhotos = PhotoStorageService(dataDirectory: cloudDir)
        let entry = JournalEntry(id: "e", date: "2026-10-01", fields: [
            JournalField(label: "剃须皂", value: "Legacy Soap")
        ])
        var db = JournalDatabase(entries: [entry])
        let gear = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
        let bytes = Data("legacy gear photograph".utf8)
        let hash = PhotoStorageService.digest(bytes)
        var attachments = PhotoAttachments()
        XCTAssertNotNil(attachments.attach(hash, to: gear))
        db.photoAttachments = attachments
        try repo.persist(db, createBackup: false, isReadOnlyProtected: false)
        func sync() -> CloudSyncResult {
            CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        }

        let first = sync()
        XCTAssertEqual(first.status, .synced)
        XCTAssertNil(first.photoSyncFailures)
        XCTAssertEqual(first.legacyGearPhotoSyncFailures, 1)
        let cloudFile = cloudDir.appendingPathComponent("journal.json")
        let firstCloud = try Data(contentsOf: cloudFile)
        XCTAssertEqual(try JSONDecoder().decode(JournalDatabase.self, from: firstCloud).photoAttachments, attachments)
        XCTAssertEqual(sync().status, .upToDate)

        db = try XCTUnwrap(repo.load())
        db.photoAttachments?.entries["e"] = photoSet(hash, revision: r1)
        try repo.persist(db, createBackup: false, isReadOnlyProtected: false)
        let shared = sync()
        XCTAssertEqual(shared.status, .partial)
        XCTAssertEqual(shared.photoSyncFailures, 1)
        XCTAssertNil(shared.legacyGearPhotoSyncFailures)
        XCTAssertEqual(try Data(contentsOf: cloudFile), firstCloud)

        try localPhotos.storeVerified(bytes, hash: hash)
        XCTAssertEqual(sync().status, .synced)
        XCTAssertTrue(cloudPhotos.verifyPhoto(hash: hash))
        let final = try JSONDecoder().decode(JournalDatabase.self, from: Data(contentsOf: cloudFile))
        XCTAssertEqual(final.photoAttachments?.entries["e"]?.activeHashes, [hash])
        XCTAssertEqual(final.photoAttachments?.activeGearHashes, [hash])
    }

    @MainActor
    func testHealthSessionOnlySkippedOrUncertainSurvivesReopen() throws {
        let dir = try directory()
        let store = JournalStore(dataDirectoryURL: dir, loadUserPreferences: false)
        try store.upsertEntry(JournalEntry(id: "e", date: "2026-10-01", fields: [JournalField(label: "剃须皂", value: "Arko")])).get()
        let item = try XCTUnwrap(store.gearItems(for: .soap).first)
        var session = AIHealthCheckSession(savedAt: "", scopeRawValue: "currentCategory", plannedCount: 1,
            verifiedCount: 0, skippedCount: 1, unknownOrDuplicateIDCount: 0, retryRound: 0,
            updates: [], merges: [], undeterminedItems: [], failedItems: [], batchFailures: [])
        store.repository.saveAIHealthCheckSession(session)
        XCTAssertEqual(JournalRepository(dataDirectoryURL: dir).loadAIHealthCheckSession(), session)
        session.details = [AuditDetail(kind: .manualProtection, item: item, reason: "manually confirmed")]
        store.repository.saveAIHealthCheckSession(session)
        XCTAssertEqual(store.repository.loadAIHealthCheckSession()?.details, session.details)
        session.skippedCount = 0
        session.details = [.uncertain(item)]
        session.undeterminedItems = [item]
        store.repository.saveAIHealthCheckSession(session)
        XCTAssertEqual(store.repository.loadAIHealthCheckSession(), session)
        let before = store.database.pending
        try store.markPending(item.rawKeys, isPending: true).get()
        XCTAssertEqual(Set(store.database.pending), Set(before + item.rawKeys))
        XCTAssertNotEqual(AuditDetail.retryTitle(failed: 1, uncertain: 1), AuditDetail.retryTitle(failed: 0, uncertain: 1))
    }
}
