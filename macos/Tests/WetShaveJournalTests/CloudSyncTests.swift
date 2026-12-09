import XCTest
@testable import WetShaveJournal

@MainActor
final class CloudSyncTests: XCTestCase {

    private func makeTempDir(_ suffix: String = UUID().uuidString) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("wsj_cloudsync_test_\(suffix)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testBidirectionalMergeEntriesOverridesTombstonesAndUnknownFields() throws {
        let localDir = try makeTempDir("local")
        let cloudDir = try makeTempDir("cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let localJSON: [String: Any] = [
            "schemaVersion": 2,
            "entries": [
                [
                    "id": "entry-shared",
                    "date": "2026-11-20",
                    "fields": [
                        ["label": "剃须刀", "value": "Blackland Blackbird"],
                        ["label": "刀片", "value": "Feather 1st"],
                        ["label": "过程", "value": "顺横无痛BBS"]
                    ],
                    "updatedAt": "2026-11-20T10:00:00.000Z",
                    "localOnlyTag": "mac-meta"
                ],
                [
                    "id": "entry-mac-only",
                    "date": "2026-11-21",
                    "fields": [
                        ["label": "剃须刀", "value": "Wolfman WR2"],
                        ["label": "刀片", "value": "Astra SP 1st"],
                        ["label": "剃须皂", "value": "MDC Rose"]
                    ],
                    "updatedAt": "2026-11-21T08:00:00.000Z"
                ],
                [
                    "id": "entry-deleted-on-win",
                    "date": "2026-11-18",
                    "fields": [
                        ["label": "剃须刀", "value": "Merkur 34C"]
                    ],
                    "updatedAt": "2026-11-18T08:00:00.000Z"
                ]
            ],
            "duplicates": 0,
            "skipped": 0,
            "lastSync": 780_000_000.0,
            "overrides": [
                "剃须刀|blacklandblackbird": [
                    "brand": "Blackland",
                    "name": "Blackland Blackbird",
                    "material": "不锈钢",
                    "updatedAt": "2026-11-20T09:00:00.000Z"
                ]
            ],
            "pending": ["剃须刀|blacklandblackbird", "剃须皂|mdcrose"],
            "history": [],
            "macCustomExtension": ["version": 1, "flag": true]
        ]

        let remoteJSON: [String: Any] = [
            "schemaVersion": 2,
            "entries": [
                [
                    "id": "entry-shared",
                    "date": "2026-11-20",
                    "fields": [
                        ["label": "剃须刀", "value": "Blackland Blackbird Ti"],
                        ["label": "刀片", "value": "Feather 2nd"],
                        ["label": "过程", "value": "顺横逆无痛BBS"]
                    ],
                    "updatedAt": "2026-11-20T12:00:00.000Z",
                    "winOnlyTag": "win-meta"
                ],
                [
                    "id": "entry-win-only",
                    "date": "2026-11-22",
                    "fields": [
                        ["label": "剃须刀", "value": "Tatara Masamune"],
                        ["label": "刀片", "value": "Gillette Nacet 1st"],
                        ["label": "剃须皂", "value": "B&M Seville"]
                    ],
                    "updatedAt": "2026-11-22T09:00:00.000Z"
                ]
            ],
            "duplicates": 0,
            "skipped": 0,
            "lastSync": 780_000_100.0,
            "overrides": [
                "剃须刀|blacklandblackbird": [
                    "brand": "Blackland",
                    "name": "Blackland Blackbird Ti",
                    "material": "钛合金",
                    "isManuallyConfirmed": true,
                    "updatedAt": "2026-11-20T12:30:00.000Z"
                ],
                "剃须刀|tataramasamune": [
                    "brand": "Tatara",
                    "name": "Tatara Masamune",
                    "material": "不锈钢",
                    "updatedAt": "2026-11-22T09:05:00.000Z"
                ]
            ],
            "pending": [],
            "history": [],
            "deletedEntryIds": [
                "entry-deleted-on-win": "2026-11-19T08:00:00.000Z"
            ],
            "winCustomExtension": "preserved-value"
        ]

        let repo = JournalRepository(dataDirectoryURL: localDir)
        try JSONSerialization.data(withJSONObject: localJSON, options: [.sortedKeys]).write(to: repo.journalFileURL)
        try JSONSerialization.data(withJSONObject: remoteJSON, options: [.sortedKeys]).write(to: cloudDir.appendingPathComponent("journal.json"))

        let result = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        XCTAssertEqual(result.status, .synced)
        XCTAssertEqual(result.entriesAdded, 1)
        XCTAssertEqual(result.entriesUpdated, 1)
        XCTAssertEqual(result.entriesDeleted, 1)
        XCTAssertEqual(result.rulesAdded, 1)
        XCTAssertEqual(result.rulesUpdated, 1)

        // 本地回读验证
        let localData = try Data(contentsOf: repo.journalFileURL)
        let mergedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: localData) as? [String: Any])
        XCTAssertNotNil(mergedObj["macCustomExtension"])
        XCTAssertEqual(mergedObj["winCustomExtension"] as? String, "preserved-value")

        let decoded = try XCTUnwrap(repo.load())
        XCTAssertEqual(decoded.entries.map(\.id), ["entry-win-only", "entry-mac-only", "entry-shared"])
        let shared = try XCTUnwrap(decoded.entries.first { $0.id == "entry-shared" })
        XCTAssertEqual(shared.primaryRazor, "Blackland Blackbird Ti")

        // 云端手动确认过的黑鸟应从 pending 移出，而 mdcrose 仍保留 pending
        XCTAssertFalse(decoded.pending.contains("剃须刀|blacklandblackbird"))
        XCTAssertTrue(decoded.pending.contains("剃须皂|mdcrose"))
        XCTAssertEqual(decoded.overrides["剃须刀|blacklandblackbird"]?.material, "钛合金")
        XCTAssertEqual(decoded.overrides["剃须刀|tataramasamune"]?.brand, "Tatara")
        XCTAssertEqual(decoded.deletedEntryIds?["entry-deleted-on-win"], "2026-11-19T08:00:00.000Z")

        // 本地同步覆盖前必须已生成验证备份
        let backups = try FileManager.default.contentsOfDirectory(at: repo.backupsDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertGreaterThanOrEqual(backups.count, 1)

        // 再次同步应完全幂等（upToDate）
        let second = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        XCTAssertEqual(second.status, .upToDate)
    }

    func testIdenticalShavesWithDistinctIDsStaySeparateAndCustomLogosSync() throws {
        let localDir = try makeTempDir("dedup_local")
        let cloudDir = try makeTempDir("dedup_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let localJSON: [String: Any] = [
            "schemaVersion": 2,
            "entries": [
                [
                    "id": "local-bbb",
                    "date": "2026-11-25",
                    "fields": [
                        ["label": "剃须刀", "value": "Karve Overlander"],
                        ["label": "刀片", "value": "Astra SP 1st"],
                        ["label": "剃须皂", "value": "Stirling Executive Man"],
                        ["label": "过程", "value": "顺横无痛BBS"]
                    ],
                    "updatedAt": "2026-11-25T08:00:00.000Z"
                ]
            ],
            "overrides": [:],
            "pending": [],
            "history": []
        ]
        let remoteJSON: [String: Any] = [
            "schemaVersion": 2,
            "entries": [
                [
                    "id": "local-aaa",
                    "date": "2026-11-25",
                    "fields": [
                        ["label": "剃须刀", "value": "Karve Overlander"],
                        ["label": "刀片", "value": "Astra SP 1st"],
                        ["label": "剃须皂", "value": "Stirling Executive Man"],
                        ["label": "过程", "value": "顺横无痛BBS"]
                    ],
                    "updatedAt": "2026-11-25T09:00:00.000Z"
                ]
            ],
            "overrides": [:],
            "pending": [],
            "history": []
        ]

        let repo = JournalRepository(dataDirectoryURL: localDir)
        try JSONSerialization.data(withJSONObject: localJSON).write(to: repo.journalFileURL)
        try JSONSerialization.data(withJSONObject: remoteJSON).write(to: cloudDir.appendingPathComponent("journal.json"))

        // 准备双向 CustomLogos
        let localLogos = localDir.appendingPathComponent("CustomLogos", isDirectory: true)
        let cloudLogos = cloudDir.appendingPathComponent("CustomLogos", isDirectory: true)
        try FileManager.default.createDirectory(at: localLogos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloudLogos, withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4]).write(to: localLogos.appendingPathComponent("karve.png"))
        try Data([0x89, 0x50, 0x4E, 0x47, 5, 6, 7, 8]).write(to: cloudLogos.appendingPathComponent("blackland.png"))

        let result = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        XCTAssertEqual(result.status, .synced)
        XCTAssertEqual(result.logosPulled, 1)
        XCTAssertEqual(result.logosPushed, 1)

        // Neither record has evidence that its ID is an alias of the other one.
        let loaded = try XCTUnwrap(repo.load())
        XCTAssertEqual(loaded.entries.map(\.id), ["local-aaa", "local-bbb"])
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir).status, .upToDate)

        XCTAssertTrue(FileManager.default.fileExists(atPath: localLogos.appendingPathComponent("blackland.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloudLogos.appendingPathComponent("karve.png").path))
    }

    func testSameGearTwoSessionsKeepBothNotesAndPhotoSets() throws {
        let localDir = try makeTempDir(), cloudDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }
        let local = JournalRepository(dataDirectoryURL: localDir), remote = JournalRepository(dataDirectoryURL: cloudDir)
        let localPhotos = PhotoStorageService(dataDirectory: localDir)
        let remotePhotos = PhotoStorageService(dataDirectory: cloudDir)
        let morningPhoto = Data("morning photo bytes".utf8), eveningPhoto = Data("evening photo bytes".utf8)
        let morningHash = PhotoStorageService.digest(morningPhoto), eveningHash = PhotoStorageService.digest(eveningPhoto)
        try localPhotos.storeVerified(morningPhoto, hash: morningHash)
        try remotePhotos.storeVerified(eveningPhoto, hash: eveningHash)
        let gear = [JournalField(label: "剃须刀", value: "Test Razor"), JournalField(label: "剃须皂", value: "Test Soap")]
        let morning = JournalEntry(id: "am", date: "2026-11-25", fields: gear + [
            JournalField(label: "自定义备注", value: "Morning")
        ])
        let evening = JournalEntry(id: "pm", date: morning.date, fields: gear + [
            JournalField(label: "过程", value: "BBS"), JournalField(label: "自定义备注", value: "Evening")
        ])
        func database(for entry: JournalEntry, hash: String, device: String) -> JournalDatabase {
            var value = JournalDatabase(entries: [entry])
            let rev = Revision(counter: 1, deviceID: device)
            value.photoAttachments = PhotoAttachments(entries: [
                entry.id: PhotoSet(items: [hash: PhotoItemRecord(state: .active, rev: rev)], cover: PhotoCoverRecord(hash: hash, rev: rev))
            ])
            return value
        }
        try local.persist(database(for: morning, hash: morningHash, device: "local"), createBackup: false, isReadOnlyProtected: false)
        try remote.persist(database(for: evening, hash: eveningHash, device: "remote"), createBackup: false, isReadOnlyProtected: false)
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir).status, .synced)
        for repository in [local, remote] {
            let db = try XCTUnwrap(repository.load())
            XCTAssertEqual(db.entries.map(\.id), ["am", "pm"])
            XCTAssertEqual(db.entries.map { $0.fieldValue(for: "自定义备注") }, ["Morning", "Evening"])
            XCTAssertEqual(db.photoAttachments?.entries["am"]?.activeHashes, [morningHash])
            XCTAssertEqual(db.photoAttachments?.entries["pm"]?.activeHashes, [eveningHash])
        }
        XCTAssertTrue(localPhotos.verifyPhoto(hash: eveningHash))
        XCTAssertTrue(remotePhotos.verifyPhoto(hash: morningHash))
    }

    func testGearDeletionSurvivesStaleSyncAndRestoresOnlyItsOwnKeys() throws {
        let localDir = try makeTempDir(), cloudDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }
        let local = JournalRepository(dataDirectoryURL: localDir), remote = JournalRepository(dataDirectoryURL: cloudDir)
        let first = GearMutationService.planCreateQuickGear(category: .soap, name: "Test Sample Soap", brand: "Test", in: JournalDatabase())
        let base = first.plan.database
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: base).first)
        let key = try XCTUnwrap(item.rawKeys.first)
        try local.persist(base, createBackup: false, isReadOnlyProtected: false)
        try remote.persist(base, createBackup: false, isReadOnlyProtected: false)

        let deleted = GearMutationService.planDeleteGearItem(item, removeFromEntries: false, in: base).database
        let deletionRev = try XCTUnwrap(deleted.deletedGearKeys?[key])
        let recreated = GearMutationService.planCreateQuickGear(category: .soap, name: first.created.name, brand: "Test", in: deleted)
        let recreatedRev = SyncTimestamp.parseISO8601EpochMillis(recreated.plan.database.overrides[key]?.updatedAt)
        XCTAssertGreaterThan(try XCTUnwrap(recreatedRev), try XCTUnwrap(SyncTimestamp.parseISO8601EpochMillis(deletionRev)))
        try local.persist(deleted, createBackup: true, isReadOnlyProtected: false)
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir).status, .synced)
        XCTAssertNil(try remote.load()?.overrides[key])

        // An offline device returns with the old rule and a separate new item.
        let other = GearMutationService.planCreateQuickGear(category: .soap, name: "Unrelated Test Soap", brand: "Test", in: JournalDatabase())
        let otherKey = try XCTUnwrap(other.plan.database.overrides.keys.first)
        var staleRemote = base
        staleRemote.overrides[otherKey] = other.created
        try JSONEncoder().encode(staleRemote).write(to: remote.journalFileURL, options: .atomic)
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir).status, .synced)
        for repository in [local, remote] {
            let db = try XCTUnwrap(repository.load())
            XCTAssertNil(db.overrides[key])
            XCTAssertEqual(db.deletedGearKeys?[key], deletionRev)
            XCTAssertNotNil(db.overrides[otherKey])
        }
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir).status, .upToDate)

        let current = try XCTUnwrap(local.load())
        let undone = GearMutationService.planUndoLastOverrideChange(in: current).database
        XCTAssertEqual(undone.overrides[key]?.name, first.created.name)
        XCTAssertNotNil(undone.overrides[otherKey])
        try local.persist(undone, createBackup: true, isReadOnlyProtected: false)
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir).status, .synced)
        let refreshed = try XCTUnwrap(remote.load())
        XCTAssertEqual(refreshed.overrides[key]?.name, first.created.name)
        XCTAssertNotNil(refreshed.overrides[otherKey])
    }

    func testUndoOfInferredGearAlsoRestoresPendingAfterSync() throws {
        let localDir = try makeTempDir(), cloudDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }
        let local = JournalRepository(dataDirectoryURL: localDir), remote = JournalRepository(dataDirectoryURL: cloudDir)
        let entry = JournalEntry(id: "entry", date: "2026-11-25", fields: [
            JournalField(label: "剃须皂", value: "Inferred Test Soap")
        ])
        var base = JournalDatabase(entries: [entry])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: base).first)
        base.pending = item.rawKeys
        XCTAssertFalse(base.pending.isEmpty)
        XCTAssertTrue(base.overrides.isEmpty)
        try local.persist(base, createBackup: false, isReadOnlyProtected: false)
        try remote.persist(base, createBackup: false, isReadOnlyProtected: false)

        let deleted = GearMutationService.planDeleteGearItem(item, removeFromEntries: true, in: base).database
        try local.persist(deleted, createBackup: true, isReadOnlyProtected: false)
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir).status, .synced)
        XCTAssertEqual(try remote.load()?.pending, [])

        let current = try XCTUnwrap(local.load())
        let undone = GearMutationService.planUndoLastOverrideChange(in: current).database
        XCTAssertTrue(undone.overrides.isEmpty)
        try local.persist(undone, createBackup: true, isReadOnlyProtected: false)
        XCTAssertEqual(CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir).status, .synced)
        XCTAssertEqual(try remote.load()?.pending, base.pending)
        XCTAssertEqual(try remote.load()?.entries.first?.soap, entry.soap)
    }

    func testMalformedAndFutureCloudJournalsStayByteForByteUntouched() throws {
        let localDir = try makeTempDir(), cloudDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }
        let repo = JournalRepository(dataDirectoryURL: localDir)
        let remoteFile = cloudDir.appendingPathComponent("journal.json")
        let body = [
            #"{"entries":{"id":"remote","date":"2026-11-25","fields":[]}}"#,
            #"{"entries":[20]}"#,
            #"{"entries":[{"date":"2026-11-25","fields":[]}]}"#,
            #"{"entries":[{"id":" ","date":"2026-11-25","fields":[]}]}"#,
            #"{"entries":[{"id":"x","date":"2026-11-25","fields":[]},{"id":"x","date":"2026-11-25","fields":[]}]}"#,
            #"{"overrides":{}}"#,
            #"{"entries":[],"overrides":[]}"#,
            #"{"entries":[],"deletedGearKeys":{"剃须皂|test":"invalid"}}"#,
            #"{"entries":[],"deletedEntryIds":{"entry":"invalid"}}"#,
            "{\"schemaVersion\":\(JournalDatabase.currentSchemaVersion + 1),\"entries\":[{\"id\":\"latest\",\"date\":\"2026-11-25\",\"fields\":[],\"newField\":\"preserve\"}]}"
        ]
        for value in body {
            let payload = Data(value.utf8)
            try payload.write(to: remoteFile, options: .atomic)
            let result = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
            XCTAssertEqual(result.status, .error, value)
            XCTAssertNotNil(result.errorMessage)
            XCTAssertFalse(result.localDidChange)
            XCTAssertFalse(result.remoteDidChange)
            XCTAssertFalse(FileManager.default.fileExists(atPath: repo.journalFileURL.path))
            XCTAssertEqual(try Data(contentsOf: remoteFile), payload)
        }
        let future = Data(try XCTUnwrap(body.last).utf8)
        try future.write(to: repo.journalFileURL)
        let store = JournalStore(dataDirectoryURL: localDir, loadUserPreferences: false)
        XCTAssertTrue(store.isReadOnlyProtected)
        XCTAssertThrowsError(try store.save())
        XCTAssertEqual(try Data(contentsOf: repo.journalFileURL), future)
    }

    func testWritesDuringSyncForceFreshMerge() throws {
        let localDir = try makeTempDir(), cloudDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }
        let local = JournalRepository(dataDirectoryURL: localDir), remote = JournalRepository(dataDirectoryURL: cloudDir)
        func entry(_ id: String) -> JournalEntry { JournalEntry(id: id, date: "2026-11-25", fields: []) }
        var localDB = JournalDatabase(entries: [entry("local-original")])
        var remoteDB = JournalDatabase(entries: [entry("remote-original")])
        try local.persist(localDB, createBackup: false, isReadOnlyProtected: false)
        try remote.persist(remoteDB, createBackup: false, isReadOnlyProtected: false)
        var attempts = 0
        let result = CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir) {
            attempts += 1
            if attempts == 1 {
                localDB.entries.append(entry("local-new"))
                remoteDB.entries.append(entry("remote-new"))
                try local.persist(localDB, createBackup: false, isReadOnlyProtected: false)
                try JSONEncoder().encode(remoteDB).write(to: remote.journalFileURL, options: .atomic)
            }
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(result.status, .synced)
        XCTAssertTrue(result.localDidChange)
        XCTAssertTrue(result.remoteDidChange)
        let expected = ["local-new", "local-original", "remote-new", "remote-original"]
        XCTAssertEqual(try local.load()?.entries.map(\.id), expected)
        XCTAssertEqual(try remote.load()?.entries.map(\.id), expected)
    }

    func testWarmPhotoCheckDetectsSameSizeReplacementKeepingMTime() throws {
        let localDir = try makeTempDir(), cloudDir = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }
        let local = JournalRepository(dataDirectoryURL: localDir)
        let localStorage = PhotoStorageService(dataDirectory: localDir), remoteStorage = PhotoStorageService(dataDirectory: cloudDir)
        let bytes = Data("sample-photo".utf8), otherBytes = Data(repeating: 42, count: bytes.count)
        let hash = PhotoStorageService.digest(bytes)
        let revision = Revision(counter: 1, deviceID: "fixture")
        var db = JournalDatabase(entries: [JournalEntry(id: "test", date: "2026-11-25", fields: [])])
        db.photoAttachments = PhotoAttachments(entries: [
            "test": PhotoSet(items: [hash: PhotoItemRecord(state: .active, rev: revision)], cover: PhotoCoverRecord(hash: hash, rev: revision))
        ])
        try localStorage.storeVerified(bytes, hash: hash)
        try local.persist(db, createBackup: false, isReadOnlyProtected: false)
        func sync() -> CloudSyncResult {
            CloudSyncService.performBidirectionalSync(localRepository: local, cloudSyncDirectory: cloudDir)
        }
        XCTAssertEqual(sync().status, .synced)
        XCTAssertEqual(sync().status, .upToDate)
        let photo = try remoteStorage.originalURL(hash: hash)
        let originalTime = try XCTUnwrap(try photo.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        try otherBytes.write(to: photo, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: originalTime], ofItemAtPath: photo.path)
        XCTAssertEqual(sync().status, .synced)
        XCTAssertEqual(try Data(contentsOf: photo), bytes)
    }

    func testBlockedLogoSyncReportsPartialAndCanRetry() throws {
        let localDir = try makeTempDir()
        let cloudDir = try makeTempDir()
        let fm = FileManager.default
        defer {
            try? fm.removeItem(at: localDir)
            try? fm.removeItem(at: cloudDir)
        }

        let repo = JournalRepository(dataDirectoryURL: localDir)
        let cloudRepo = JournalRepository(dataDirectoryURL: cloudDir)
        let journal = JournalDatabase(entries: [JournalEntry(id: "local-1", date: "2026-11-26", fields: [])])
        try repo.persist(journal, createBackup: false, isReadOnlyProtected: false)

        let localLogos = localDir.appendingPathComponent("CustomLogos", isDirectory: true)
        let cloudLogos = cloudDir.appendingPathComponent("CustomLogos")
        let logoName = "karve.png"
        let logoData = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4])
        try fm.createDirectory(at: localLogos, withIntermediateDirectories: true)
        try logoData.write(to: localLogos.appendingPathComponent(logoName))
        try Data().write(to: cloudLogos)

        let first = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        XCTAssertEqual(first.status, .partial)
        XCTAssertEqual(first.logoSyncFailures, 1)
        XCTAssertTrue(first.remoteDidChange)
        XCTAssertEqual(try cloudRepo.load()?.entries, journal.entries)

        let stillBlocked = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        XCTAssertEqual(stillBlocked.status, .partial)
        XCTAssertEqual(stillBlocked.logosPushed, 0)
        XCTAssertTrue(stillBlocked.summaryText(isEnglish: false).contains("品牌图标同步未完成"))

        try fm.removeItem(at: cloudLogos)
        let retried = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        XCTAssertEqual(retried.status, .synced)
        XCTAssertEqual(retried.logosPushed, 1)
        XCTAssertNil(retried.logoSyncFailures)
        XCTAssertEqual(try Data(contentsOf: cloudLogos.appendingPathComponent(logoName)), logoData)

        let upToDate = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: cloudDir)
        XCTAssertEqual(upToDate.status, .upToDate)
    }

    func testUnavailableCloudDirectoryDegradesGracefullyWithoutCreatingFolder() throws {
        let localDir = try makeTempDir("unavail_local")
        defer { try? FileManager.default.removeItem(at: localDir) }

        let missingCloud = FileManager.default.temporaryDirectory
            .appendingPathComponent("wsj_unmounted_cloud_\(UUID().uuidString)", isDirectory: true)
        let repo = JournalRepository(dataDirectoryURL: localDir)
        let initial = JournalDatabase(entries: [
            JournalEntry(id: "local-1", date: "2026-11-26", fields: [JournalField(label: "剃须刀", value: "Henson")])
        ])
        try repo.persist(initial, createBackup: false, isReadOnlyProtected: false)

        let result = CloudSyncService.performBidirectionalSync(localRepository: repo, cloudSyncDirectory: missingCloud)
        XCTAssertEqual(result.status, .unavailable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingCloud.path))

        // 本地数据毫发无损
        let reloaded = try XCTUnwrap(repo.load())
        XCTAssertEqual(reloaded.entries.count, 1)
        XCTAssertEqual(reloaded.entries[0].id, "local-1")
    }

    func testCanQuitForUpdateWaitsForDebouncedCloudSync() async throws {
        let localDir = try makeTempDir("quit_debounce_local")
        let cloudDir = try makeTempDir("quit_debounce_cloud")
        defer {
            try? FileManager.default.removeItem(at: localDir)
            try? FileManager.default.removeItem(at: cloudDir)
        }

        let store = JournalStore(dataDirectoryURL: localDir, loadUserPreferences: false)
        store.cloudSyncDirectoryPath = cloudDir.path
        XCTAssertTrue(store.canQuitForUpdate)

        store.scheduleDebouncedCloudSync()
        XCTAssertTrue(store.hasPendingCloudSync)
        XCTAssertFalse(store.canQuitForUpdate)

        let result = await store.syncWithCloudDirectory(manual: false)
        XCTAssertTrue(result.status == .synced || result.status == .upToDate)
        XCTAssertFalse(store.hasPendingCloudSync)
        XCTAssertTrue(store.canQuitForUpdate)
    }
}
