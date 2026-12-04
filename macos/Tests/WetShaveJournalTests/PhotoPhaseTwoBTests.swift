import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import WetShaveJournal

@MainActor
final class PhotoPhaseTwoBTests: XCTestCase {
    private func tempDir(_ prefix: String = "wsj-p2b-") throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/" + prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeImageData(width: Int, height: Int, r: CGFloat, g: CGFloat, b: CGFloat) throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dst = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dst, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dst))
        return out as Data
    }

    private func writeImageFile(in dir: URL, name: String, width: Int = 320, height: Int = 240, r: CGFloat, g: CGFloat, b: CGFloat) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try makeImageData(width: width, height: height, r: r, g: g, b: b).write(to: url)
        return url
    }

    func testEntryAttachSetCoverRemovePreservesOriginalAndReloads() throws {
        let dataDir = try tempDir("wsj-p2b-entry-")
        let cacheDir = try tempDir("wsj-p2b-cache-")
        let mediaDir = try tempDir("wsj-p2b-media-")
        let img1 = try writeImageFile(in: mediaDir, name: "one.png", r: 0.85, g: 0.25, b: 0.20)
        let img2 = try writeImageFile(in: mediaDir, name: "two.png", r: 0.15, g: 0.55, b: 0.85)

        let store = JournalStore(dataDirectoryURL: dataDir, photoCacheDirectoryURL: cacheDir, loadUserPreferences: false)
        let entry = JournalEntry(id: "local-sotd-1", date: "2026-11-10", fields: [
            JournalField(label: "剃须刀", value: "Blutt BR-1 0.99")
        ])
        try store.upsertEntry(entry).get()

        // 重复传入同一张图自动去重
        let hashes = try store.attachPhotos(urls: [img1, img2, img1], toEntry: entry.id).get()
        XCTAssertEqual(hashes.count, 2)
        let h1 = hashes[0]
        let h2 = hashes[1]

        XCTAssertEqual(store.entryCoverPhotoHash(for: entry.id), h1)
        XCTAssertEqual(store.entryPhotoHashes(for: entry.id).first, h1)
        XCTAssertEqual(Set(store.entryPhotoHashes(for: entry.id)), Set([h1, h2]))
        XCTAssertEqual(store.photoAvailability(hash: h1), .ready)
        XCTAssertEqual(store.photoAvailability(hash: h2), .ready)

        // 切换封面主图 -> 主图排首位
        try store.setEntryPhotoCover(h2, forEntry: entry.id).get()
        XCTAssertEqual(store.entryCoverPhotoHash(for: entry.id), h2)
        XCTAssertEqual(store.entryPhotoHashes(for: entry.id), [h2, h1])

        // 移除当前主图 -> 仅撤引用（保留墓碑），不删原文件，封面回落至剩余照片
        try store.removeEntryPhoto(h2, fromEntry: entry.id).get()
        XCTAssertEqual(store.entryPhotoHashes(for: entry.id), [h1])
        XCTAssertEqual(store.entryCoverPhotoHash(for: entry.id), h1)
        XCTAssertEqual(store.database.photoAttachments?.entries[entry.id]?.items[h2]?.state, .removed)
        XCTAssertTrue(store.photoStorage.verifyPhoto(hash: h2), "Removing attachment must never delete original photo blob")

        // 重新从磁盘加载验证持久化完整
        let reloaded = JournalStore(dataDirectoryURL: dataDir, photoCacheDirectoryURL: cacheDir, loadUserPreferences: false)
        XCTAssertEqual(reloaded.entryPhotoHashes(for: entry.id), [h1])
        XCTAssertEqual(reloaded.entryCoverPhotoHash(for: entry.id), h1)
    }

    func testUpsertEntryWithStagedPhotosPersistsBeforeCommitAndHonorsReadOnly() throws {
        let dataDir = try tempDir("wsj-p2b-staged-")
        let cacheDir = try tempDir("wsj-p2b-cache-")
        let store = JournalStore(dataDirectoryURL: dataDir, photoCacheDirectoryURL: cacheDir, loadUserPreferences: false)

        let rawA = try makeImageData(width: 400, height: 300, r: 0.2, g: 0.7, b: 0.3)
        let rawB = try makeImageData(width: 400, height: 300, r: 0.9, g: 0.6, b: 0.1)
        let prepA = try store.photoStorage.preparePhoto(data: rawA)
        let prepB = try store.photoStorage.preparePhoto(data: rawB)

        XCTAssertFalse(store.isLocalPhotoPresent(hash: prepA.hash))

        // 只读保护态必须拒绝落盘与写入
        store.isReadOnlyProtected = true
        let entry = JournalEntry(id: "local-sotd-ro", date: "2026-11-11", fields: [
            JournalField(label: "剃须刀", value: "Wolfman WR2")
        ])
        let blocked = store.upsertEntry(
            entry,
            photoPatch: PhotoAttachmentPatch(addedHashes: [prepA.hash], coverHash: prepA.hash),
            stagedPhotos: [(prepA.hash, prepA.data)]
        )
        if case .success = blocked {
            XCTFail("Read-only protection should block staging photo persistence")
        }
        XCTAssertFalse(store.isLocalPhotoPresent(hash: prepA.hash))

        // 解除只读保护后，新建日记同时原子挂两张图并指定第二张为主图
        store.isReadOnlyProtected = false
        try store.upsertEntry(
            entry,
            photoPatch: PhotoAttachmentPatch(addedHashes: [prepA.hash, prepB.hash], coverHash: prepB.hash),
            stagedPhotos: [(prepA.hash, prepA.data), (prepB.hash, prepB.data)]
        ).get()

        XCTAssertEqual(store.photoAvailability(hash: prepA.hash), .ready)
        XCTAssertEqual(store.photoAvailability(hash: prepB.hash), .ready)
        XCTAssertEqual(store.entryCoverPhotoHash(for: entry.id), prepB.hash)
        XCTAssertEqual(store.entryPhotoHashes(for: entry.id), [prepB.hash, prepA.hash])

        // 编辑该日记：撤下 prepB，保留 prepA
        try store.upsertEntry(
            entry,
            photoPatch: PhotoAttachmentPatch(removedHashes: [prepB.hash], coverHash: prepA.hash)
        ).get()
        XCTAssertEqual(store.entryPhotoHashes(for: entry.id), [prepA.hash])
        XCTAssertEqual(store.entryCoverPhotoHash(for: entry.id), prepA.hash)
        XCTAssertTrue(store.photoStorage.verifyPhoto(hash: prepB.hash))
    }

    func testMissingAndCorruptPhotoPendingSyncStatusAndCloudRecovery() async throws {
        let localDir = try tempDir("wsj-p2b-local-")
        let cloudDir = try tempDir("wsj-p2b-cloud-")
        let cacheDir = try tempDir("wsj-p2b-cache-")

        let store = JournalStore(dataDirectoryURL: localDir, photoCacheDirectoryURL: cacheDir, loadUserPreferences: false)
        let cloudStorage = PhotoStorageService(dataDirectory: cloudDir)

        let raw = try makeImageData(width: 256, height: 256, r: 0.4, g: 0.3, b: 0.8)
        let hash = try cloudStorage.importPhoto(data: raw)

        let entry = JournalEntry(id: "local-sync-1", date: "2026-11-12", fields: [
            JournalField(label: "剃须刀", value: "Blackbird Ti")
        ])
        // 模拟本地 journal.json 已有照片引用，但本机 Photos/ 尚未同步到文件
        try store.upsertEntry(
            entry,
            photoPatch: PhotoAttachmentPatch(addedHashes: [hash], coverHash: hash)
        ).get()

        XCTAssertEqual(store.photoAvailability(hash: hash), .pendingSync)
        XCTAssertFalse(store.isLocalPhotoPresent(hash: hash))

        // 异步缩略图读取在缺图时应报错，供 UI 展示「照片待同步」占位卡
        do {
            _ = try await store.photoStorage.thumbnail(hash: hash, pixels: 128)
            XCTFail("Expected missing photo thumbnail load to throw")
        } catch {
            // Expected
        }

        // 损坏文件同样应判定为 pendingSync
        try FileManager.default.createDirectory(at: store.photoStorage.directory, withIntermediateDirectories: true)
        try Data("corrupted".utf8).write(to: try store.photoStorage.originalURL(hash: hash))
        XCTAssertEqual(store.photoAvailability(hash: hash), .pendingSync)

        // 配置云盘目录并重试同步 -> 拉取完好照片后恢复 ready 且可解码缩略图
        let tokenBefore = store.photoReloadToken
        store.cloudSyncDirectoryPath = cloudDir.path
        await store.retryPhotoSync()

        XCTAssertEqual(store.photoAvailability(hash: hash), .ready)
        XCTAssertGreaterThan(store.photoReloadToken, tokenBefore)
        let thumb = try await store.photoStorage.thumbnail(hash: hash, pixels: 128)
        XCTAssertEqual(thumb.width, 128)
        XCTAssertEqual(thumb.height, 128)
    }

    func testGearPhotosAttachCoverRemoveAndReadAcrossRenameMergeSplitUndo() throws {
        let dataDir = try tempDir("wsj-p2b-gear-")
        let cacheDir = try tempDir("wsj-p2b-cache-")
        let mediaDir = try tempDir("wsj-p2b-media-")
        let img1 = try writeImageFile(in: mediaDir, name: "g1.png", r: 0.9, g: 0.2, b: 0.2)
        let img2 = try writeImageFile(in: mediaDir, name: "g2.png", r: 0.2, g: 0.8, b: 0.3)
        let img3 = try writeImageFile(in: mediaDir, name: "g3.png", r: 0.2, g: 0.3, b: 0.9)

        let store = JournalStore(dataDirectoryURL: dataDir, photoCacheDirectoryURL: cacheDir, loadUserPreferences: false)
        try store.upsertEntry(JournalEntry(id: "e1", date: "2026-11-01", fields: [
            JournalField(label: "剃须皂", value: "Soap Alpha")
        ])).get()
        try store.upsertEntry(JournalEntry(id: "e2", date: "2026-11-02", fields: [
            JournalField(label: "剃须皂", value: "Soap Beta")
        ])).get()

        let soapA = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Alpha" }))
        let soapB = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Beta" }))

        // 挂图、设主图、移除引用（保留原文件）
        let attachedA = try store.attachPhotos(urls: [img1, img2], toGear: soapA).get()
        let h1 = attachedA[0]
        let h2 = attachedA[1]
        XCTAssertEqual(store.gearCoverPhotoHash(for: soapA), h1)
        XCTAssertEqual(store.gearPhotoHashes(for: soapA), [h1, h2])

        try store.setGearPhotoCover(h2, forGear: soapA).get()
        XCTAssertEqual(store.gearCoverPhotoHash(for: soapA), h2)
        XCTAssertEqual(store.gearPhotoHashes(for: soapA), [h2, h1])

        try store.removeGearPhoto(h1, fromGear: soapA).get()
        XCTAssertEqual(store.gearPhotoHashes(for: soapA), [h2])
        XCTAssertTrue(store.photoStorage.verifyPhoto(hash: h1))

        // 重新挂回 h1，验证可正常复活且主图保持 h2
        _ = try store.attachPhotos(urls: [img1], toGear: soapA).get()
        XCTAssertEqual(store.gearPhotoHashes(for: soapA), [h2, h1])
        XCTAssertEqual(store.gearCoverPhotoHash(for: soapA), h2)

        // 改名后读取照片归属不乱
        var renamedOv = GearOverride.from(item: soapA)
        renamedOv.name = "Artisan Soap Alpha Renamed"
        renamedOv.model = "Alpha Renamed"
        try store.updateGearItem(rawKeys: soapA.rawKeys, category: .soap, newOverride: renamedOv).get()

        let renamedA = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Artisan Soap Alpha Renamed" }))
        XCTAssertEqual(store.gearCoverPhotoHash(for: renamedA), h2)
        XCTAssertEqual(store.gearPhotoHashes(for: renamedA), [h2, h1])

        // 给 Soap Beta 挂图 h3，然后将 renamedA 合并至 soapB
        let h3 = try XCTUnwrap(store.attachPhotos(urls: [img3], toGear: soapB).get().first)
        XCTAssertEqual(store.gearCoverPhotoHash(for: soapB), h3)

        try store.mergeGearItem(source: renamedA, into: soapB).get()
        let mergedB = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Beta" }))
        XCTAssertEqual(store.gearCoverPhotoHash(for: mergedB), h3)
        XCTAssertEqual(store.gearPhotoHashes(for: mergedB).first, h3)
        XCTAssertEqual(Set(store.gearPhotoHashes(for: mergedB)), Set([h1, h2, h3]))

        // 撤销合并 -> 两件器材各自照片与主图完整还原
        try store.undoLastOverrideChange().get()
        let restoredA = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Artisan Soap Alpha Renamed" }))
        let restoredB = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Beta" }))
        XCTAssertEqual(store.gearCoverPhotoHash(for: restoredB), h3)
        XCTAssertEqual(store.gearPhotoHashes(for: restoredB), [h3])
        XCTAssertEqual(Set(store.gearPhotoHashes(for: restoredA)), Set([h1, h2]))

        // 源有图、目标无图合并 -> 目标继承源照片
        try store.upsertEntry(JournalEntry(id: "e3", date: "2026-11-03", fields: [
            JournalField(label: "剃须皂", value: "Soap Gamma")
        ])).get()
        let soapC = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Gamma" }))
        XCTAssertTrue(store.gearPhotoHashes(for: soapC).isEmpty)

        try store.mergeGearItem(source: restoredA, into: soapC).get()
        let mergedC = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Gamma" }))
        XCTAssertEqual(store.gearCoverPhotoHash(for: mergedC), h2)
        XCTAssertEqual(store.gearPhotoHashes(for: mergedC), [h2, h1])

        // 拆出原 Soap Alpha 写法 -> 原主体保留照片，拆出新器材不串图
        let alphaKey = "剃须皂|\(GearKnowledgeBase.normalizeKey("Soap Alpha"))"
        let splitKey = try XCTUnwrap(mergedC.rawKeys.first(where: { $0 == alphaKey }))
        try store.splitRawKey(splitKey, from: mergedC).get()
        let remainingC = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Gamma" }))
        let splitItem = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.rawKeys.contains(splitKey) && $0.id != remainingC.id }))
        XCTAssertEqual(store.gearCoverPhotoHash(for: remainingC), h2)
        XCTAssertEqual(store.gearPhotoHashes(for: remainingC), [h2, h1])
        XCTAssertTrue(store.gearPhotoHashes(for: splitItem).isEmpty)
    }

    func testNewGearCreationWithStagedPhotosAndSimultaneousRenamePlusPhotoEdit() throws {
        let dataDir = try tempDir("wsj-p2b-newgear-")
        let cacheDir = try tempDir("wsj-p2b-cache-")
        let store = JournalStore(dataDirectoryURL: dataDir, photoCacheDirectoryURL: cacheDir, loadUserPreferences: false)

        let p1 = try store.photoStorage.preparePhoto(data: try makeImageData(width: 240, height: 240, r: 0.1, g: 0.4, b: 0.7))
        let p2 = try store.photoStorage.preparePhoto(data: try makeImageData(width: 240, height: 240, r: 0.7, g: 0.4, b: 0.1))
        let p3 = try store.photoStorage.preparePhoto(data: try makeImageData(width: 240, height: 240, r: 0.4, g: 0.7, b: 0.2))

        // 新增器材同时挂载两张实拍图并指定第二张为主图
        let newOv = GearOverride(brand: "Blutt", name: "Blutt BR-1 0.86", model: "BR-1 0.86", status: .active)
        try store.updateGearItem(
            rawKeys: [],
            category: .razor,
            newOverride: newOv,
            clearPending: true,
            photoPatch: PhotoAttachmentPatch(addedHashes: [p1.hash, p2.hash], coverHash: p2.hash),
            stagedPhotos: [(p1.hash, p1.data), (p2.hash, p2.data)]
        ).get()

        let created = try XCTUnwrap(store.gearItems(for: .razor).first(where: { $0.name == "Blutt BR-1 0.86" }))
        XCTAssertEqual(store.gearCoverPhotoHash(for: created), p2.hash)
        XCTAssertEqual(store.gearPhotoHashes(for: created), [p2.hash, p1.hash])

        // 同时改名 + 加 p3 + 撤 p1 + 切主图为 p3
        var editedOv = GearOverride.from(item: created)
        editedOv.name = "Blutt BR-1 0.99"
        editedOv.model = "BR-1 0.99"
        try store.updateGearItem(
            rawKeys: created.rawKeys,
            category: .razor,
            newOverride: editedOv,
            clearPending: true,
            photoPatch: PhotoAttachmentPatch(addedHashes: [p3.hash], removedHashes: [p1.hash], coverHash: p3.hash),
            stagedPhotos: [(p3.hash, p3.data)]
        ).get()

        let renamed = try XCTUnwrap(store.gearItems(for: .razor).first(where: { $0.name == "Blutt BR-1 0.99" }))
        XCTAssertEqual(store.gearCoverPhotoHash(for: renamed), p3.hash)
        XCTAssertEqual(store.gearPhotoHashes(for: renamed), [p3.hash, p2.hash])
        XCTAssertTrue(store.photoStorage.verifyPhoto(hash: p1.hash))
    }
}
