import Foundation
import SwiftUI

enum PhotoAvailability: Equatable, Sendable {
    case ready
    case pendingSync
}

struct GearPhotoBatchBinding: Sendable {
    let item: GearItem
    let hash: String
    let jpegData: Data
    let replaceExistingCover: Bool
}

/// 应用主状态协调器（R01）：
/// - 负责 SwiftUI 可观察状态、统一事务提交、版本号驱动缓存失效（R02 / R04）
/// - 持久化、备忘录同步、器材聚合、器材变更规划与统计计算已全部下沉至可独立测试的服务模块
@MainActor
final class JournalStore: ObservableObject {
    @Published private(set) var database: JournalDatabase = JournalDatabase()
    private(set) var revision: UInt64 = 1

    @Published var appearanceMode: AppearanceMode = .system {
        didSet {
            guard persistPreferences else { return }
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: "WetShaveJournal.AppearanceMode")
        }
    }

    @Published var language: AppLanguage = .system {
        didSet {
            L10n.currentLanguage = language
            cachedStatisticsSnapshot = nil
            guard persistPreferences else { return }
            UserDefaults.standard.set(language.rawValue, forKey: "WetShaveJournal.Language")
        }
    }

    private var isBootstrappingAIConfig: Bool = false
    private let persistPreferences: Bool

    @Published var aiConfig: AIConfig = AIConfig() {
        didSet {
            guard !isBootstrappingAIConfig, persistPreferences else { return }
            aiConfig.saveNonSensitiveToUserDefaults()
            if aiConfig.apiKey != oldValue.apiKey {
                do {
                    try aiConfig.saveAPIKeyToLocalStore()
                    keychainWarningMessage = nil
                } catch {
                    keychainWarningMessage = error.localizedDescription
                    showToast(error.localizedDescription, isLoading: false)
                }
            }
        }
    }

    @Published var keychainWarningMessage: String? = nil
    /// 解码失败只读保护
    @Published var isReadOnlyProtected: Bool = false
    @Published var loadErrorMessage: String? = nil

    @Published var isSyncing: Bool = false
    @Published var isRecognizingBatch: Bool = false
    @Published var toast: ToastState? = nil

    // 云盘双端同步状态（默认关闭，用户选择同步目录后自动启用）
    private static let cloudSyncDirDefaultsKey = "WetShaveJournal.CloudSyncDirectoryPath"
    private static let lastCloudSyncAtDefaultsKey = "WetShaveJournal.LastCloudSyncAt"

    @Published var cloudSyncDirectoryPath: String = ""
    @Published var isCloudSyncing: Bool = false
    @Published private(set) var hasPendingCloudSync: Bool = false
    @Published var lastCloudSyncAt: String? = nil
    @Published var lastCloudSyncResult: CloudSyncResult? = nil

    var canQuitForUpdate: Bool {
        !isSyncing && !isCloudSyncing && !hasPendingCloudSync && !isRecognizingBatch
    }

    private var hasPerformedStartupCloudSync: Bool = false
    private var pendingFollowUpCloudSync: Bool = false
    private var cloudSyncDebounceTask: Task<Void, Never>? = nil
    private var customLogoObserver: NSObjectProtocol? = nil

    private var toastDismissTask: Task<Void, Never>? = nil
    private var cachedCatalogSnapshot: GearCatalogSnapshot? = nil
    private var cachedStatisticsSnapshot: StatisticsSnapshot? = nil

    let repository: JournalRepository
    let photoStorage: PhotoStorageService
    @Published private(set) var photoReloadToken: UInt64 = 0
    var dataDirectoryURL: URL { repository.dataDirectoryURL }
    var journalFileURL: URL { repository.journalFileURL }
    var backupsDirectoryURL: URL { repository.backupsDirectoryURL }

    var deletedSourceIDs: [String] { database.deletedSourceIDs ?? [] }

    init(
        dataDirectoryURL: URL = JournalRepository.defaultAppSupportDirectory(),
        photoCacheDirectoryURL: URL? = nil,
        loadUserPreferences: Bool = true
    ) {
        self.repository = JournalRepository(dataDirectoryURL: dataDirectoryURL)
        self.photoStorage = PhotoStorageService(dataDirectory: dataDirectoryURL, cacheDirectory: photoCacheDirectoryURL)
        self.persistPreferences = loadUserPreferences

        var migrationWarning: String? = nil
        if loadUserPreferences {
            if let saved = UserDefaults.standard.string(forKey: "WetShaveJournal.AppearanceMode"),
               let mode = AppearanceMode(rawValue: saved) {
                self.appearanceMode = mode
            }
            if let savedLang = UserDefaults.standard.string(forKey: "WetShaveJournal.Language"),
               let lang = AppLanguage(rawValue: savedLang) {
                self.language = lang
                L10n.currentLanguage = lang
            } else {
                L10n.currentLanguage = .system
            }

            isBootstrappingAIConfig = true
            let migrated = AIConfig.loadWithLocalSecretMigration()
            self.aiConfig = migrated.config
            self.keychainWarningMessage = migrated.warning
            migrationWarning = migrated.warning
            isBootstrappingAIConfig = false

            self.cloudSyncDirectoryPath = UserDefaults.standard.string(forKey: Self.cloudSyncDirDefaultsKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.lastCloudSyncAt = UserDefaults.standard.string(forKey: Self.lastCloudSyncAtDefaultsKey)

            self.customLogoObserver = NotificationCenter.default.addObserver(
                forName: BrandLogoCache.customLogoDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleDebouncedCloudSync()
                }
            }
        }

        load()
        if let warning = migrationWarning, !isReadOnlyProtected {
            showToast(warning, isLoading: false)
        }
    }

    deinit {
        if let observer = customLogoObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - 修订号驱动的只读衍生快照（R02 / R04）

    var catalogSnapshot: GearCatalogSnapshot {
        if let cached = cachedCatalogSnapshot, cached.revision == revision {
            return cached
        }
        let built = GearCatalogService.buildSnapshot(from: database, revision: revision)
        cachedCatalogSnapshot = built
        return built
    }

    var statisticsSnapshot: StatisticsSnapshot {
        let isEn = L10n.isEnglish
        if let cached = cachedStatisticsSnapshot, cached.revision == revision, cached.isEnglish == isEn {
            return cached
        }
        let built = StatisticsEngine.buildSnapshot(database: database, revision: revision, isEnglish: isEn)
        cachedStatisticsSnapshot = built
        return built
    }

    private func invalidateDerivedCaches() {
        revision &+= 1
        cachedCatalogSnapshot = nil
        cachedStatisticsSnapshot = nil
    }

    func parsedProcess(for entry: JournalEntry) -> ParsedProcess {
        if let hit = statisticsSnapshot.parsedProcessByEntryID[entry.id] {
            return hit
        }
        return ProcessParser.parse(entry.processText)
    }

    static func parseProcess(_ text: String) -> ParsedProcess {
        ProcessParser.parse(text)
    }

    // MARK: - 本机私有凭据存储与 Toast

    func clearAIAPIKey() {
        do {
            try LocalSecretStore.delete()
            UserDefaults.standard.removeObject(forKey: AIConfig.legacyAPIKeyDefaultsKey)
            isBootstrappingAIConfig = true
            aiConfig.apiKey = ""
            isBootstrappingAIConfig = false
            keychainWarningMessage = nil
            showToast(L10n.t("已清除本机保存的 API Key", "Cleared saved API key"), isLoading: false)
        } catch {
            keychainWarningMessage = error.localizedDescription
            showToast(error.localizedDescription, isLoading: false)
        }
    }

    func showToast(_ message: String, isLoading: Bool = false) {
        toastDismissTask?.cancel()
        toastDismissTask = nil

        let newToast = ToastState(id: UUID(), message: message, isLoading: isLoading)
        toast = newToast

        guard !isLoading else { return }
        let targetID = newToast.id
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self = self, self.toast?.id == targetID else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                    self.toast = nil
                }
            }
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            toast = nil
        }
    }

    // MARK: - 统一加载与事务提交

    func load() {
        do {
            if let decoded = try repository.load() {
                self.database = decoded
            } else {
                self.database = JournalDatabase()
            }
            self.isReadOnlyProtected = false
            self.loadErrorMessage = nil
            invalidateDerivedCaches()
        } catch {
            print("读取 journal.json 失败: \(error)")
            self.isReadOnlyProtected = true
            self.loadErrorMessage = error.localizedDescription
            self.showToast(
                L10n.t("读取 journal.json 失败，已启用只读保护防止覆盖原数据", "Failed to read journal.json. Read-only protection enabled."),
                isLoading: false
            )
        }
    }

    /// 唯一事务提交入口：先通过仓储原子写入（高风险操作前先创建并校验独立备份），写入成功后才更新内存与刷新缓存版本
    private func commit(_ candidate: JournalDatabase, createBackup: Bool = false, triggerCloudSync: Bool = true) throws {
        do {
            try repository.persist(candidate, createBackup: createBackup, isReadOnlyProtected: isReadOnlyProtected)
        } catch JournalPersistenceError.staleSnapshot {
            load()
            throw JournalPersistenceError.staleSnapshot
        }
        self.database = candidate
        invalidateDerivedCaches()
        if triggerCloudSync {
            scheduleDebouncedCloudSync()
        }
    }

    func save(createBackup: Bool = false) throws {
        do {
            try repository.persist(self.database, createBackup: createBackup, isReadOnlyProtected: isReadOnlyProtected)
        } catch JournalPersistenceError.staleSnapshot {
            load()
            throw JournalPersistenceError.staleSnapshot
        }
    }

    // MARK: - 日记增删改（含 S05 删除墓碑保护与云盘双端删除墓碑）

    private func persistStagedPhotos(_ stagedPhotos: [(hash: String, data: Data)]) throws -> Bool {
        guard !isReadOnlyProtected else {
            throw JournalPersistenceError.readOnlyProtected
        }
        var wroteAny = false
        for item in stagedPhotos {
            if !photoStorage.verifyPhoto(hash: item.hash) {
                try photoStorage.storeVerified(item.data, hash: item.hash)
                wroteAny = true
            }
        }
        return wroteAny
    }

    @discardableResult
    func upsertEntry(
        _ entry: JournalEntry,
        selectedGearBindings: [(category: GearCategory, insertedText: String, item: GearItem)] = [],
        photoPatch: PhotoAttachmentPatch? = nil,
        stagedPhotos: [(hash: String, data: Data)] = []
    ) -> Result<Void, Error> {
        let wrotePhotos: Bool
        do {
            wrotePhotos = try persistStagedPhotos(stagedPhotos)
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }

        var candidate = database
        var updated = entry
        updated.locallyModified = true
        updated.hasSyncConflict = nil
        updated.suspectedDuplicate = nil
        updated.updatedAt = SyncTimestamp.nowISO8601()

        // 若用户在新建/编辑 SOTD 时通过联想菜单点选了某件器材的规范显示名，
        // 为该规范名持久化一条同源 override 映射，确保与历史别名 100% 归为同一器材绝不分裂
        for binding in selectedGearBindings {
            let trimmed = binding.insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let effectiveRaw = binding.category == .blade
                ? GearKnowledgeBase.parseBladeUsage(trimmed).baseName
                : trimmed
            let normKey = "\(binding.category.rawValue)|\(GearKnowledgeBase.normalizeKey(effectiveRaw))"
            if candidate.overrides[normKey] == nil {
                var targetOv = GearSanitizer.sanitizeOverride(
                    GearOverride.from(item: binding.item),
                    category: binding.category
                )
                targetOv.updatedAt = updated.updatedAt
                candidate.overrides[normKey] = targetOv
                candidate.pending.removeAll { $0 == normKey }
            }
        }

        if var tombstones = candidate.deletedEntryIds {
            tombstones.removeValue(forKey: updated.id)
            candidate.deletedEntryIds = tombstones.isEmpty ? nil : tombstones
        }

        if let idx = candidate.entries.firstIndex(where: { $0.id == updated.id }) {
            if updated.sourceFingerprint == nil {
                updated.sourceFingerprint = candidate.entries[idx].sourceFingerprint
            }
            candidate.entries[idx] = updated
        } else {
            candidate.entries.append(updated)
        }
        candidate.entries.sort(by: JournalEntry.timelineOrder)

        if let patch = photoPatch, !patch.isEmpty {
            var attachments = candidate.photoAttachments ?? PhotoAttachments()
            if attachments.applyEntryPatch(patch, to: updated.id) {
                candidate.photoAttachments = attachments
            }
        }

        do {
            try commit(candidate, createBackup: false)
            if wrotePhotos {
                photoReloadToken &+= 1
            }
            return .success(())
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    @discardableResult
    func deleteEntry(_ entry: JournalEntry) -> Result<Void, Error> {
        var candidate = database
        candidate.entries.removeAll { $0.id == entry.id }
        candidate.photoAttachments?.removeEntryPhotos(entry.id)

        // S05：对非本地创建的导入记录（来源备忘录）记录最小 tombstone，防止下次正常同步复活
        let isImportedNote = !entry.id.hasPrefix("local-")
        if isImportedNote {
            var deleted = candidate.deletedSourceIDs ?? []
            if !deleted.contains(entry.id) {
                deleted.append(entry.id)
                deleted.sort()
            }
            candidate.deletedSourceIDs = deleted
        }

        // 云盘双端同步删除墓碑（带 ISO8601 删除时间），避免一端删除后在另一端同步复活
        var entryTombstones = candidate.deletedEntryIds ?? [:]
        entryTombstones[entry.id] = SyncTimestamp.nowISO8601()
        candidate.deletedEntryIds = entryTombstones

        do {
            try commit(candidate, createBackup: false)
            return .success(())
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    // MARK: - 器材查询与统计代理（全部复用 revision 绑定缓存）

    func resolveGear(category: GearCategory, rawValue: String) -> (key: String, override: GearOverride) {
        GearCatalogService.resolveGear(category: category, rawValue: rawValue, in: database)
    }

    func gearItems(for category: GearCategory) -> [GearItem] {
        catalogSnapshot.items(for: category)
    }

    func allPendingItems() -> [GearItem] {
        catalogSnapshot.pendingItems
    }

    func catalogNamesByCategory() -> [GearCategory: [String]] {
        catalogSnapshot.catalogNamesByCategory
    }

    func brandGroups(for category: GearCategory) -> [BrandGroup] {
        catalogSnapshot.brandGroups(for: category)
    }

    func brandGroups(for items: [GearItem]) -> [BrandGroup] {
        GearCatalogService.brandGroups(for: items)
    }

    func searchCandidates(for category: GearCategory, query: String) -> [GearItem] {
        GearCatalogService.searchCandidates(in: gearItems(for: category), query: query)
    }

    func eligibleDrawItems(for category: GearCategory, matchingRazor razor: GearItem? = nil, matchingBlade blade: GearItem? = nil) -> [GearItem] {
        GearCatalogService.eligibleDrawItems(
            in: gearItems(for: category),
            category: category,
            matchingRazor: razor,
            matchingBlade: blade
        )
    }

    func rawEntrySamples(forRawKey rawKey: String, category: GearCategory) -> (display: String, count: Int) {
        GearCatalogService.rawEntrySamples(forRawKey: rawKey, category: category, in: database)
    }

    func isRazorAdjustable(_ razorText: String) -> Bool {
        GearCatalogService.isRazorAdjustable(razorText, in: database)
    }

    func suggestedNextUseCount(forBlade baseBladeName: String) -> Int {
        GearCatalogService.suggestedNextUseCount(forBlade: baseBladeName, in: database)
    }

    func referencedEntryCount(for item: GearItem) -> Int {
        GearCatalogService.referencedEntryCount(for: item, in: database)
    }

    func razorBladeComboStats() -> [RazorBladeComboStat] {
        statisticsSnapshot.comboStats
    }

    func bladeLongevityStats() -> [BladeLongevityStat] {
        statisticsSnapshot.bladeLongevityStats
    }

    var gearImportIdentities: Set<GearIdentity> {
        Set(GearCategory.allCases.flatMap { category in
            gearItems(for: category).map(GearIdentity.init(item:))
        })
    }

    func importGear(_ items: [GearImportItem]) throws -> Int {
        guard !isReadOnlyProtected else { throw JournalPersistenceError.readOnlyProtected }
        var seen = gearImportIdentities
        var occupied = Set(database.overrides.keys)
        for category in GearCategory.allCases {
            for item in gearItems(for: category) { occupied.formUnion(item.rawKeys) }
        }
        var candidate = database
        var inserted = 0
        for item in items where seen.insert(item.identity).inserted {
            let category = item.category.rawValue
            var key = "\(category)|\(GearKnowledgeBase.normalizeKey(item.rule.name))"
            // Variants can share a display name. Preserve every existing alias mapping.
            if occupied.contains(key) { key = "\(category)|import-\(UUID().uuidString)" }
            occupied.insert(key)
            var rule = item.rule
            rule.updatedAt = SyncTimestamp.nowISO8601()
            candidate.overrides[key] = rule
            if item.pending { candidate.pending.append(key) }
            inserted += 1
        }
        if inserted > 0 {
            try repository.createVerifiedBackup(fallbackDatabase: database)
            try commit(candidate)
        }
        return inserted
    }

    func exportGearLibraryCSV() -> String {
        GearCatalogService.exportGearLibraryCSV(catalog: catalogSnapshot)
    }

    func buildDiagnosisStatsSummary() -> String {
        StatisticsEngine.buildDiagnosisStatsSummary(
            database: database,
            catalog: catalogSnapshot,
            snapshot: statisticsSnapshot
        )
    }

    // MARK: - 器材变更（全部经 GearMutationService 规划后走统一事务提交）

    private func executePlan(_ plan: GearMutationPlan) -> Result<Void, Error> {
        guard plan.didMutate else {
            if !plan.toastMessage.isEmpty {
                showToast(plan.toastMessage, isLoading: false)
            }
            return .success(())
        }
        do {
            try commit(plan.database, createBackup: plan.shouldBackup)
            if !plan.toastMessage.isEmpty {
                showToast(plan.toastMessage, isLoading: false)
            }
            return .success(())
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    @discardableResult
    func updateGearItem(
        rawKeys: [String],
        category: GearCategory,
        newOverride: GearOverride,
        clearPending: Bool = true,
        photoPatch: PhotoAttachmentPatch? = nil,
        stagedPhotos: [(hash: String, data: Data)] = []
    ) -> Result<Void, Error> {
        let wrotePhotos: Bool
        do {
            wrotePhotos = try persistStagedPhotos(stagedPhotos)
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }

        var plan = GearMutationService.planUpdateGearItem(
            rawKeys: rawKeys,
            category: category,
            newOverride: newOverride,
            clearPending: clearPending,
            in: database
        )

        if let patch = photoPatch, !patch.isEmpty {
            let normalizedOverride = GearSanitizer.sanitizeOverride(newOverride, category: category)
            let newNormKey = "\(category.rawValue)|\(GearKnowledgeBase.normalizeKey(normalizedOverride.name))"
            let canonicalDisplayKey = "\(category.rawValue)|\(GearKnowledgeBase.normalizeKey(normalizedOverride.canonicalDisplayName))"
            var effectiveKeys = Set(rawKeys)
            effectiveKeys.insert(newNormKey)
            if plan.database.overrides[canonicalDisplayKey]?.fingerprint == normalizedOverride.fingerprint {
                effectiveKeys.insert(canonicalDisplayKey)
            }
            var attachments = plan.database.photoAttachments ?? PhotoAttachments()
            if attachments.groupIDs(category: category, keys: Array(effectiveKeys)).count > 1 {
                attachments.reconcile(in: plan.database)
            }
            if attachments.applyGearPatch(patch, category: category, keys: Array(effectiveKeys)) {
                plan.database.photoAttachments = attachments
                plan.didMutate = true
            }
        }

        let result = executePlan(plan)
        if case .success = result, wrotePhotos {
            photoReloadToken &+= 1
        }
        return result
    }

    // MARK: - 照片附件查询与管理（日记 / 器材实拍）

    func photoAvailability(hash: String) -> PhotoAvailability {
        photoStorage.verifyPhoto(hash: hash) ? .ready : .pendingSync
    }

    func isLocalPhotoPresent(hash: String) -> Bool {
        photoStorage.localPhotoExists(hash: hash)
    }

    func retryPhotoSync() async {
        if hasCloudSyncDirectory {
            _ = await syncWithCloudDirectory(manual: true)
        } else {
            photoReloadToken &+= 1
            showToast(
                L10n.t("未配置云盘同步目录，已重新检查本地照片", "Cloud sync folder not configured; rechecked local photos"),
                isLoading: false
            )
        }
    }

    func entryPhotoSet(for entryID: String) -> PhotoSet {
        database.photoAttachments?.entryPhotoSet(for: entryID) ?? PhotoSet()
    }

    func entryPhotoHashes(for entryID: String) -> [String] {
        entryPhotoSet(for: entryID).orderedActiveHashes
    }

    func entryCoverPhotoHash(for entryID: String) -> String? {
        entryPhotoSet(for: entryID).effectiveCover
    }

    func gearPhotoSet(for item: GearItem) -> PhotoSet {
        let keys = item.rawKeys.isEmpty ? [item.canonicalKey] : item.rawKeys
        return database.photoAttachments?.gearPhotoSet(category: item.category, keys: keys) ?? PhotoSet()
    }

    func gearPhotoHashes(for item: GearItem) -> [String] {
        gearPhotoSet(for: item).orderedActiveHashes
    }

    func gearCoverPhotoHash(for item: GearItem) -> String? {
        gearPhotoSet(for: item).effectiveCover
    }

    @discardableResult
    func attachPhotos(urls: [URL], toEntry entryID: String) -> Result<[String], Error> {
        guard !isReadOnlyProtected else {
            let err = JournalPersistenceError.readOnlyProtected
            showToast(err.localizedDescription, isLoading: false)
            return .failure(err)
        }
        var importedHashes: [String] = []
        do {
            for url in urls {
                let hash = try photoStorage.importPhoto(from: url)
                if !importedHashes.contains(hash) {
                    importedHashes.append(hash)
                }
            }
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
        switch attachPhotoHashes(importedHashes, toEntry: entryID) {
        case .success:
            photoReloadToken &+= 1
            return .success(importedHashes)
        case .failure(let error):
            return .failure(error)
        }
    }

    @discardableResult
    func attachPhoto(data: Data, toEntry entryID: String) -> Result<String, Error> {
        guard !isReadOnlyProtected else {
            let err = JournalPersistenceError.readOnlyProtected
            showToast(err.localizedDescription, isLoading: false)
            return .failure(err)
        }
        let hash: String
        do {
            hash = try photoStorage.importPhoto(data: data)
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
        switch attachPhotoHashes([hash], toEntry: entryID) {
        case .success:
            photoReloadToken &+= 1
            return .success(hash)
        case .failure(let error):
            return .failure(error)
        }
    }

    @discardableResult
    func attachPhotoHashes(_ hashes: [String], toEntry entryID: String, coverHash: String? = nil) -> Result<Void, Error> {
        let patch = PhotoAttachmentPatch(addedHashes: hashes, coverHash: coverHash)
        return applyEntryPhotoPatch(patch, toEntry: entryID)
    }

    @discardableResult
    func setEntryPhotoCover(_ hash: String, forEntry entryID: String) -> Result<Void, Error> {
        applyEntryPhotoPatch(PhotoAttachmentPatch(coverHash: hash), toEntry: entryID)
    }

    @discardableResult
    func removeEntryPhoto(_ hash: String, fromEntry entryID: String) -> Result<Void, Error> {
        applyEntryPhotoPatch(PhotoAttachmentPatch(removedHashes: [hash]), toEntry: entryID)
    }

    @discardableResult
    func applyEntryPhotoPatch(_ patch: PhotoAttachmentPatch, toEntry entryID: String) -> Result<Void, Error> {
        guard !patch.isEmpty else { return .success(()) }
        var candidate = database
        var attachments = candidate.photoAttachments ?? PhotoAttachments()
        guard attachments.applyEntryPatch(patch, to: entryID) else {
            return .success(())
        }
        candidate.photoAttachments = attachments
        do {
            try commit(candidate, createBackup: false)
            return .success(())
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    @discardableResult
    func attachPhotos(urls: [URL], toGear item: GearItem) -> Result<[String], Error> {
        guard !isReadOnlyProtected else {
            let err = JournalPersistenceError.readOnlyProtected
            showToast(err.localizedDescription, isLoading: false)
            return .failure(err)
        }
        var importedHashes: [String] = []
        do {
            for url in urls {
                let hash = try photoStorage.importPhoto(from: url)
                if !importedHashes.contains(hash) {
                    importedHashes.append(hash)
                }
            }
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
        switch attachPhotoHashes(importedHashes, toGear: item) {
        case .success:
            photoReloadToken &+= 1
            return .success(importedHashes)
        case .failure(let error):
            return .failure(error)
        }
    }

    @discardableResult
    func attachPhoto(data: Data, toGear item: GearItem) -> Result<String, Error> {
        guard !isReadOnlyProtected else {
            let err = JournalPersistenceError.readOnlyProtected
            showToast(err.localizedDescription, isLoading: false)
            return .failure(err)
        }
        let hash: String
        do {
            hash = try photoStorage.importPhoto(data: data)
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
        switch attachPhotoHashes([hash], toGear: item) {
        case .success:
            photoReloadToken &+= 1
            return .success(hash)
        case .failure(let error):
            return .failure(error)
        }
    }

    @discardableResult
    func attachPhotoHashes(_ hashes: [String], toGear item: GearItem, coverHash: String? = nil) -> Result<Void, Error> {
        applyGearPhotoPatch(PhotoAttachmentPatch(addedHashes: hashes, coverHash: coverHash), toGear: item)
    }

    @discardableResult
    func setGearPhotoCover(_ hash: String, forGear item: GearItem) -> Result<Void, Error> {
        applyGearPhotoPatch(PhotoAttachmentPatch(coverHash: hash), toGear: item)
    }

    @discardableResult
    func removeGearPhoto(_ hash: String, fromGear item: GearItem) -> Result<Void, Error> {
        applyGearPhotoPatch(PhotoAttachmentPatch(removedHashes: [hash]), toGear: item)
    }

    @discardableResult
    func applyGearPhotoPatch(
        _ patch: PhotoAttachmentPatch,
        toGear item: GearItem,
        stagedPhotos: [(hash: String, data: Data)] = []
    ) -> Result<Void, Error> {
        guard !patch.isEmpty else { return .success(()) }
        let wrotePhotos: Bool
        do {
            wrotePhotos = try persistStagedPhotos(stagedPhotos)
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
        let keys = item.rawKeys.isEmpty ? [item.canonicalKey] : item.rawKeys
        var candidate = database
        var attachments = candidate.photoAttachments ?? PhotoAttachments()
        if attachments.groupIDs(category: item.category, keys: keys).count > 1 {
            attachments.reconcile(in: candidate)
        }
        guard attachments.applyGearPatch(patch, category: item.category, keys: keys) else {
            return .success(())
        }
        candidate.photoAttachments = attachments
        do {
            try commit(candidate, createBackup: false)
            if wrotePhotos {
                photoReloadToken &+= 1
            }
            return .success(())
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    /// 批量将多张已复核实拍照片一次性落盘并通过写入协调器原子提交 `photoAttachments` 引用
    @discardableResult
    func commitGearPhotoBindings(_ bindings: [GearPhotoBatchBinding]) -> Result<Void, Error> {
        guard !bindings.isEmpty else { return .success(()) }
        let staged = bindings.map { (hash: $0.hash, data: $0.jpegData) }
        let wrotePhotos: Bool
        do {
            wrotePhotos = try persistStagedPhotos(staged)
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }

        var candidate = database
        var attachments = candidate.photoAttachments ?? PhotoAttachments()
        var didChange = false

        for binding in bindings {
            let keys = binding.item.rawKeys.isEmpty ? [binding.item.canonicalKey] : binding.item.rawKeys
            if attachments.groupIDs(category: binding.item.category, keys: keys).count > 1 {
                attachments.reconcile(in: candidate)
            }
            let existingCover = attachments.gearPhotoSet(category: binding.item.category, keys: keys).effectiveCover
            let desiredCover: String? = (binding.replaceExistingCover || existingCover == nil) ? binding.hash : nil
            let patch = PhotoAttachmentPatch(addedHashes: [binding.hash], coverHash: desiredCover)
            if attachments.applyGearPatch(patch, category: binding.item.category, keys: keys) {
                didChange = true
            }
        }

        guard didChange else {
            if wrotePhotos {
                photoReloadToken &+= 1
            }
            return .success(())
        }

        candidate.photoAttachments = attachments
        do {
            try commit(candidate, createBackup: false)
            photoReloadToken &+= 1
            return .success(())
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    @discardableResult
    func applyAuditProposals(updates: [GearAuditUpdateProposal], merges: [GearAuditMergeProposal]) -> Result<Void, Error> {
        let plan = GearMutationService.planApplyAuditProposals(updates: updates, merges: merges, in: database)
        return executePlan(plan)
    }

    @discardableResult
    func mergeGearItem(source: GearItem, into target: GearItem) -> Result<Void, Error> {
        switch GearMutationService.planMergeGearItem(source: source, into: target, in: database) {
        case .success(let plan):
            return executePlan(plan)
        case .failure(let error):
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    @discardableResult
    func splitRawKey(_ rawKey: String, from item: GearItem) -> Result<Void, Error> {
        let plan = GearMutationService.planSplitRawKey(rawKey, from: item, in: database)
        return executePlan(plan)
    }

    func createQuickGear(category: GearCategory, name: String, brand: String? = nil) -> Result<GearOverride, Error> {
        let (plan, created) = GearMutationService.planCreateQuickGear(category: category, name: name, brand: brand, in: database)
        switch executePlan(plan) {
        case .success: return .success(created)
        case .failure(let err): return .failure(err)
        }
    }

    @discardableResult
    func markPending(_ rawKeys: [String], isPending: Bool) -> Result<Void, Error> {
        let plan = GearMutationService.planMarkPending(rawKeys, isPending: isPending, in: database)
        return executePlan(plan)
    }

    @discardableResult
    func deleteGearItem(_ item: GearItem, removeFromEntries: Bool) -> Result<Void, Error> {
        let plan = GearMutationService.planDeleteGearItem(item, removeFromEntries: removeFromEntries, in: database)
        return executePlan(plan)
    }

    @discardableResult
    func undoLastOverrideChange() -> Result<Void, Error> {
        let plan = GearMutationService.planUndoLastOverrideChange(in: database)
        return executePlan(plan)
    }

    // MARK: - 统一 4 格式 SOTD 文本导出（默认省略个人自由备注）

    func formatSOTDForSharing(
        _ entry: JournalEntry,
        format: SOTDTextExportFormat = .standard,
        includeFreeNote: Bool = false
    ) -> String {
        let isEn = L10n.isEnglish
        let useEnglishLabels = (format == .dfsBBCode || format == .redditMarkdown) ? true : (format == .xiaohongshu ? false : isEn)

        struct ResolvedRow {
            let category: GearCategory
            let slotLabel: String
            let baseName: String
            let extras: [String]
        }

        func localizedLabel(for category: GearCategory, english: Bool) -> String {
            if english {
                switch category {
                case .razor: return "Razor"
                case .blade: return "Blade"
                case .brush: return "Brush"
                case .soap: return "Soap"
                case .preShave: return "Pre-Shave"
                case .afterShave: return "Aftershave"
                case .bowl: return "Bowl"
                }
            } else {
                switch category {
                case .razor: return "剃须刀"
                case .blade: return "刀片"
                case .brush: return "剃须刷"
                case .soap: return "剃须皂"
                case .preShave: return "须前"
                case .afterShave: return "须后"
                case .bowl: return "剃须碗"
                }
            }
        }

        func displayBrand(_ raw: String, english: Bool) -> String {
            guard english else { return raw }
            switch raw {
            case "仿刀": return "Clone"
            case "品牌未注明", "无品牌": return "Unknown Brand"
            default: return raw
            }
        }

        func resolveRow(category: GearCategory, raw: String, index: Int, totalInCategory: Int) -> ResolvedRow {
            let (_, ov) = resolveGear(category: category, rawValue: raw)
            let brand = displayBrand(ov.brand, english: useEnglishLabels)
            let model = ov.displayModel
            let isGenericBrand = ov.brand.isEmpty || ov.brand == "品牌未注明" || ov.brand == "无品牌" || ov.brand == "仿刀"
            let baseName = isGenericBrand
                ? model
                : (model.lowercased().hasPrefix(brand.lowercased()) ? model : "\(brand) \(model)")

            var extras: [String] = []
            switch category {
            case .razor:
                extras.append(contentsOf: GearSpecFormatter.specTags(category: .razor, override: ov))
            case .blade:
                let parsed = GearKnowledgeBase.parseBladeUsage(raw)
                if let u = parsed.useCount {
                    extras.append(useEnglishLabels ? L10n.ordinal(u) : "第 \(u) 次")
                }
            case .brush:
                if let hb = ov.handleBrand, !hb.isEmpty {
                    extras.append(useEnglishLabels ? "\(hb) Handle" : "\(hb) 柄")
                }
                extras.append(contentsOf: GearSpecFormatter.specTags(category: .brush, override: ov))
                if let ks = ov.knotSize, !ks.isEmpty { extras.append(ks) }
            case .soap, .afterShave:
                if ov.isSample == true { extras.append(useEnglishLabels ? "Sample" : "小样") }
            default:
                break
            }

            let baseLabel = localizedLabel(for: category, english: useEnglishLabels)
            let slotLabel = totalInCategory > 1 ? "\(baseLabel) \(index + 1)" : baseLabel
            return ResolvedRow(category: category, slotLabel: slotLabel, baseName: baseName, extras: extras)
        }

        var rows: [ResolvedRow] = []
        let razors = entry.fieldValues(matching: ["剃须刀"])
        for (i, r) in razors.enumerated() {
            rows.append(resolveRow(category: .razor, raw: r, index: i, totalInCategory: razors.count))
        }
        let blades = entry.fieldValues(matching: ["刀片"])
        for (i, b) in blades.enumerated() {
            rows.append(resolveRow(category: .blade, raw: b, index: i, totalInCategory: blades.count))
        }
        if !entry.brush.isEmpty {
            rows.append(resolveRow(category: .brush, raw: entry.brush, index: 0, totalInCategory: 1))
        }
        if !entry.soap.isEmpty {
            rows.append(resolveRow(category: .soap, raw: entry.soap, index: 0, totalInCategory: 1))
        }
        if !entry.bowl.isEmpty {
            rows.append(resolveRow(category: .bowl, raw: entry.bowl, index: 0, totalInCategory: 1))
        }
        if !entry.preShave.isEmpty && entry.preShave != "无" {
            rows.append(resolveRow(category: .preShave, raw: entry.preShave, index: 0, totalInCategory: 1))
        }
        if !entry.afterShave.isEmpty && entry.afterShave != "无" {
            rows.append(resolveRow(category: .afterShave, raw: entry.afterShave, index: 0, totalInCategory: 1))
        }

        func localizedLoading(_ raw: String, english: Bool) -> String {
            switch raw {
            case "挖取": return english ? "Scoop" : "挖取"
            case "刷取": return english ? "Brush Load" : "刷取"
            case "涂抹", "涂取": return english ? "Apply" : "涂抹"
            default: return raw
            }
        }
        func localizedLathering(_ raw: String, english: Bool) -> String {
            switch raw {
            case "碗起": return english ? "Bowl Lather" : "碗起"
            case "脸起": return english ? "Face Lather" : "脸起"
            case "手起": return english ? "Hand Lather" : "手起"
            default: return raw
            }
        }
        func localizedPass(_ pass: ShavePassType, english: Bool) -> String {
            if english {
                switch pass {
                case .wtg: return "WTG"
                case .xtg: return "XTG"
                case .atg: return "ATG"
                case .pickup: return "Pickup"
                }
            }
            return pass.rawValue
        }
        func localizedIrritation(_ irr: IrritationLevel, english: Bool) -> String {
            if english {
                switch irr {
                case .painless: return "Painless"
                case .mild: return "Mild"
                case .stinging: return "Stinging"
                }
            }
            return irr.rawValue
        }

        var prepParts: [String] = []
        if !entry.loadingMethod.isEmpty { prepParts.append(localizedLoading(entry.loadingMethod, english: useEnglishLabels)) }
        if !entry.pureLatheringMethod.isEmpty { prepParts.append(localizedLathering(entry.pureLatheringMethod, english: useEnglishLabels)) }
        if entry.hotTowel { prepParts.append(useEnglishLabels ? "Hot Towel" : "热敷") }
        if entry.afterShower.hasPrefix("是") { prepParts.append(useEnglishLabels ? "Post-Shower" : "浴后") }
        if entry.alum.hasPrefix("是") { prepParts.append(useEnglishLabels ? "Alum" : "明矾") }

        let proc = parsedProcess(for: entry)
        var passParts: [String] = []
        if !proc.passes.isEmpty {
            let passStr = proc.passes.map { step in
                let name = localizedPass(step.pass, english: useEnglishLabels)
                if step.setting.isEmpty { return name }
                return useEnglishLabels ? "\(name) (#\(step.setting))" : "\(name)(\(step.setting)档)"
            }.joined(separator: useEnglishLabels ? ", " : " / ")
            passParts.append(passStr)
        }
        if let irr = proc.irritation { passParts.append(localizedIrritation(irr, english: useEnglishLabels)) }
        if let res = proc.result { passParts.append(res.rawValue) }
        if includeFreeNote, !proc.note.isEmpty {
            passParts.append(proc.note)
        }

        switch format {
        case .standard:
            var lines: [String] = []
            lines.append(useEnglishLabels ? "**SOTD · \(entry.date)**" : "SOTD · \(entry.date)")
            lines.append("")
            for row in rows {
                let detail = row.extras.isEmpty ? "" : (useEnglishLabels ? " (\(row.extras.joined(separator: " · ")))" : "（\(row.extras.joined(separator: " · "))）")
                lines.append(useEnglishLabels ? "* **\(row.slotLabel):** \(row.baseName)\(detail)" : "• \(row.slotLabel)：\(row.baseName)\(detail)")
            }
            if !prepParts.isEmpty {
                lines.append(useEnglishLabels ? "* **Prep & Lather:** \(prepParts.joined(separator: " · "))" : "• 流程：\(prepParts.joined(separator: " · "))")
            }
            if !passParts.isEmpty {
                lines.append(useEnglishLabels ? "* **Result:** \(passParts.joined(separator: " · "))" : "• 过程：\(passParts.joined(separator: " · "))")
            }
            return lines.joined(separator: "\n")

        case .xiaohongshu:
            func emoji(for cat: GearCategory) -> String {
                switch cat {
                case .razor: return "⚙️"
                case .blade: return "🔪"
                case .brush: return "🖌️"
                case .soap: return "🧼"
                case .bowl: return "🥣"
                case .preShave: return "🧴"
                case .afterShave: return "💧"
                }
            }
            var lines: [String] = []
            lines.append("🪒 今日湿剃 SOTD · \(entry.date)")
            lines.append("")
            for row in rows {
                let detail = row.extras.isEmpty ? "" : "（\(row.extras.joined(separator: " · "))）"
                lines.append("\(emoji(for: row.category)) \(row.slotLabel)：\(row.baseName)\(detail)")
            }
            if !prepParts.isEmpty || !passParts.isEmpty {
                lines.append("")
            }
            if !prepParts.isEmpty {
                lines.append("🫧 流程：\(prepParts.joined(separator: " · "))")
            }
            if !passParts.isEmpty {
                lines.append("✨ 体验：\(passParts.joined(separator: " · "))")
            }
            lines.append("")
            lines.append("#湿剃 #SOTD #男士理容")
            return lines.joined(separator: "\n")

        case .dfsBBCode:
            var lines: [String] = []
            lines.append("[b]SOTD - \(SOTDTextEscaper.escapeBBCode(entry.date))[/b]")
            lines.append("")
            lines.append("[list]")
            for row in rows {
                let safeName = SOTDTextEscaper.escapeBBCode(row.baseName)
                let detail = row.extras.isEmpty ? "" : " (\(SOTDTextEscaper.escapeBBCode(row.extras.joined(separator: " · "))))"
                lines.append("[*][b]\(row.slotLabel):[/b] \(safeName)\(detail)")
            }
            if !prepParts.isEmpty {
                lines.append("[*][b]Prep & Lather:[/b] \(SOTDTextEscaper.escapeBBCode(prepParts.joined(separator: " · ")))")
            }
            if !passParts.isEmpty {
                lines.append("[*][b]Result:[/b] \(SOTDTextEscaper.escapeBBCode(passParts.joined(separator: " · ")))")
            }
            lines.append("[/list]")
            return lines.joined(separator: "\n")

        case .redditMarkdown:
            var lines: [String] = []
            lines.append("**SOTD - \(SOTDTextEscaper.escapeMarkdown(entry.date))**")
            lines.append("")
            for row in rows {
                let safeName = SOTDTextEscaper.escapeMarkdown(row.baseName)
                let detail = row.extras.isEmpty ? "" : " (\(SOTDTextEscaper.escapeMarkdown(row.extras.joined(separator: " · "))))"
                lines.append("* **\(row.slotLabel):** \(safeName)\(detail)")
            }
            if !prepParts.isEmpty {
                lines.append("* **Prep & Lather:** \(SOTDTextEscaper.escapeMarkdown(prepParts.joined(separator: " · ")))")
            }
            if !passParts.isEmpty {
                lines.append("* **Result:** \(SOTDTextEscaper.escapeMarkdown(passParts.joined(separator: " · ")))")
            }
            return lines.joined(separator: "\n")
        }
    }

    // MARK: - 批量识别待确认器材

    func recognizeAllPending() async {
        guard !isReadOnlyProtected else {
            showToast(JournalPersistenceError.readOnlyProtected.localizedDescription, isLoading: false)
            return
        }
        guard !isRecognizingBatch else { return }
        isRecognizingBatch = true
        defer { isRecognizingBatch = false }

        let keys = database.pending
        guard !keys.isEmpty else {
            showToast(L10n.t("当前没有待确认器材", "No pending items to review"), isLoading: false)
            return
        }

        var preSnapshotByKey: [String: (fingerprint: String?, isManual: Bool)] = [:]
        for key in keys {
            let ov = database.overrides[key]
            preSnapshotByKey[key] = (ov?.fingerprint, ov?.isManuallyConfirmed == true)
        }

        let currentAI = aiConfig
        var collectedUpdates: [(key: String, override: GearOverride)] = []
        var skippedManualCount = 0
        var lowConfidenceCount = 0

        for (idx, key) in keys.enumerated() {
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2, let cat = GearCategory(rawValue: parts[0]) else { continue }
            let existing = database.overrides[key]

            if existing?.isManuallyConfirmed == true {
                skippedManualCount += 1
                continue
            }

            let queryName = existing?.name ?? parts[1]
            showToast(
                L10n.t("正在识别 (\(idx + 1)/\(keys.count))：\(queryName)", "Recognizing (\(idx + 1)/\(keys.count)): \(queryName)"),
                isLoading: true
            )

            let res = await WebGearRecognizer.shared.recognize(name: queryName, category: cat, aiConfig: currentAI)
            guard res.confidence >= 0.72 else {
                lowConfidenceCount += 1
                continue
            }

            var updated = existing ?? GearOverride(
                brand: res.suggestedBrand ?? "品牌未注明",
                name: res.suggestedName ?? queryName,
                status: cat == .blade ? .inStock : .active
            )
            if let b = res.suggestedBrand, !b.isEmpty { updated.brand = b }
            if let hb = res.suggestedHandleBrand, !hb.isEmpty { updated.handleBrand = hb }
            if let n = res.suggestedName, !n.isEmpty { updated.name = n }
            if let m = res.suggestedModel { updated.model = m }
            if let rt = res.razorType { updated.razorType = rt }
            if let adj = res.isAdjustable { updated.isAdjustable = adj }
            if let sl = res.isSlant { updated.isSlant = sl }
            if let mat = res.material { updated.material = mat }
            if let pt = res.plateType { updated.plateType = pt }
            if let gap = res.gapOrSpec { updated.gapOrSpec = gap }
            if let blt = res.bladeType { updated.bladeType = blt }
            if let bm = res.brushMaterial { updated.brushMaterial = bm }
            if let bt = res.badgerTreatment { updated.badgerTreatment = bt }
            if let bb = res.badgerBand { updated.badgerBand = bb }
            if updated.soapBase == nil, updated.soapBaseCleared != true { updated.soapBase = res.soapBase }
            if updated.scentNotes == nil, updated.scentNotesCleared != true { updated.scentNotes = res.scentNotes }
            if let ks = res.knotSize { updated.knotSize = ks }
            if let sh = res.knotShape { updated.knotShape = sh }
            updated.recognizedSource = res.sourceSummary
            updated = GearSanitizer.sanitizeOverride(updated, category: cat, extraNotes: res.notes)

            collectedUpdates.append((key: key, override: updated))
        }

        var candidate = database
        var updatedCount = 0
        var skippedConcurrentCount = 0
        var validUpdates: [(key: String, override: GearOverride)] = []

        for item in collectedUpdates {
            let liveOv = candidate.overrides[item.key]
            let pre = preSnapshotByKey[item.key]
            if liveOv?.isManuallyConfirmed == true || liveOv?.fingerprint != pre?.fingerprint {
                skippedConcurrentCount += 1
                continue
            }
            validUpdates.append(item)
        }

        let totalSkipped = skippedManualCount + skippedConcurrentCount
        guard !validUpdates.isEmpty else {
            showToast(
                L10n.t(
                    "识别完成：未自动写入（低置信度保留待确认 \(lowConfidenceCount) 件，跳过人工/并发修改 \(totalSkipped) 件）",
                    "Done: no auto-writes (\(lowConfidenceCount) low-confidence kept pending, \(totalSkipped) manual/modified skipped)"
                ),
                isLoading: false
            )
            return
        }

        GearMutationService.pushHistory(into: &candidate)
        let batchNowISO = SyncTimestamp.nowISO8601()
        for item in validUpdates {
            var stamped = item.override
            stamped.updatedAt = batchNowISO
            candidate.overrides[item.key] = stamped
            candidate.pending.removeAll { $0 == item.key }
            updatedCount += 1
        }

        do {
            try commit(candidate, createBackup: true)
            let pendingCount = database.pending.count
            if totalSkipped > 0 {
                showToast(
                    L10n.t(
                        "识别完成：已自动确认 \(updatedCount) 件，跳过人工/已修改 \(totalSkipped) 件，剩余 \(pendingCount) 件待核对",
                        "Done: \(updatedCount) confirmed, \(totalSkipped) manual/modified skipped, \(pendingCount) still pending"
                    ),
                    isLoading: false
                )
            } else {
                showToast(
                    L10n.t(
                        "识别完成：已自动确认 \(updatedCount) 件，剩余 \(pendingCount) 件待核对",
                        "Done: \(updatedCount) confirmed, \(pendingCount) still pending"
                    ),
                    isLoading: false
                )
            }
        } catch {
            showToast(error.localizedDescription, isLoading: false)
        }
    }

    // MARK: - Apple 备忘录同步（S01 / S04 / S05）

    @discardableResult
    func applySyncedNotes(_ notes: [RawAppleNote], allowReimportDeleted: Bool = false) -> Result<NotesSyncPlan, Error> {
        let plan = NotesSyncService.planSync(notes: notes, into: database, allowReimportDeleted: allowReimportDeleted)
        do {
            try commit(plan.database, createBackup: plan.shouldBackup)
            showToast(plan.summaryToast(totalCount: database.entries.count), isLoading: false)
            return .success(plan)
        } catch {
            showToast(error.localizedDescription, isLoading: false)
            return .failure(error)
        }
    }

    func syncFromAppleNotes(allowReimportDeleted: Bool = false) async {
        guard !isReadOnlyProtected else {
            showToast(JournalPersistenceError.readOnlyProtected.localizedDescription, isLoading: false)
            return
        }
        guard !isSyncing else { return }
        isSyncing = true
        showToast(
            allowReimportDeleted
                ? L10n.t("正在从 Apple 备忘录恢复已删记录...", "Restoring deleted entries from Apple Notes...")
                : L10n.t("正在读取 Apple 备忘录...", "Syncing from Apple Notes..."),
            isLoading: true
        )
        defer { isSyncing = false }

        let candidatePaths: [String] = [
            Bundle.main.path(forResource: "read-notes", ofType: "js"),
            "/Applications/WetShaveJournal.app/Contents/Resources/read-notes.js",
            "/Users/EthanAn/Applications/WetShaveJournal.app/Contents/Resources/read-notes.js",
            "/Applications/湿剃日记.app/Contents/Resources/read-notes.js"
        ].compactMap { $0 }

        guard let scriptPath = candidatePaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            showToast(NotesSyncError.scriptNotFound.localizedDescription, isLoading: false)
            return
        }

        let outputResult = await NotesSyncService.runAppleNotesScript(scriptPath: scriptPath, timeoutSeconds: 30)
        switch outputResult {
        case .failure(let error):
            showToast(
                L10n.t("备忘录同步失败：\(error.localizedDescription)", "Notes sync failed: \(error.localizedDescription)"),
                isLoading: false
            )
        case .success(let jsonString):
            guard let data = jsonString.data(using: .utf8),
                  let notes = try? JSONDecoder().decode([RawAppleNote].self, from: data) else {
                showToast(NotesSyncError.invalidJSON.localizedDescription, isLoading: false)
                return
            }
            _ = applySyncedNotes(notes, allowReimportDeleted: allowReimportDeleted)
        }
    }

    // MARK: - 云盘双端自动同步（journal.json + CustomLogos/）

    var hasCloudSyncDirectory: Bool {
        !cloudSyncDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func setCloudSyncDirectory(_ url: URL) {
        let trimmed = url.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cloudSyncDirectoryPath = trimmed
        if persistPreferences {
            UserDefaults.standard.set(trimmed, forKey: Self.cloudSyncDirDefaultsKey)
        }
        Task {
            await syncWithCloudDirectory(manual: true)
        }
    }

    func clearCloudSyncDirectory() {
        cloudSyncDebounceTask?.cancel()
        cloudSyncDebounceTask = nil
        pendingFollowUpCloudSync = false
        hasPendingCloudSync = false
        cloudSyncDirectoryPath = ""
        lastCloudSyncResult = nil
        if persistPreferences {
            UserDefaults.standard.removeObject(forKey: Self.cloudSyncDirDefaultsKey)
        }
        showToast(
            L10n.t("已关闭云盘同步（本地与云端文件均保持不变）", "Cloud sync disabled (local and cloud files kept intact)"),
            isLoading: false
        )
    }

    func performStartupCloudSyncIfConfigured() async {
        guard !hasPerformedStartupCloudSync else { return }
        hasPerformedStartupCloudSync = true
        guard hasCloudSyncDirectory, !isReadOnlyProtected else { return }
        await syncWithCloudDirectory(manual: false)
    }

    func scheduleDebouncedCloudSync() {
        guard hasCloudSyncDirectory, !isReadOnlyProtected else {
            hasPendingCloudSync = false
            return
        }
        hasPendingCloudSync = true
        cloudSyncDebounceTask?.cancel()
        cloudSyncDebounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.syncWithCloudDirectory(manual: false)
        }
    }

    @discardableResult
    func syncWithCloudDirectory(manual: Bool) async -> CloudSyncResult {
        let trimmedPath = cloudSyncDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else {
            hasPendingCloudSync = false
            let disabled = CloudSyncResult(status: .disabled, syncedAt: SyncTimestamp.nowISO8601())
            lastCloudSyncResult = disabled
            return disabled
        }
        guard !isReadOnlyProtected else {
            hasPendingCloudSync = false
            let err = CloudSyncResult(
                status: .error,
                syncedAt: SyncTimestamp.nowISO8601(),
                errorMessage: JournalPersistenceError.readOnlyProtected.localizedDescription
            )
            lastCloudSyncResult = err
            if manual {
                showToast(err.summaryText(isEnglish: L10n.isEnglish), isLoading: false)
            }
            return err
        }
        if isCloudSyncing {
            pendingFollowUpCloudSync = true
            hasPendingCloudSync = true
            return lastCloudSyncResult ?? CloudSyncResult(status: .upToDate, syncedAt: SyncTimestamp.nowISO8601())
        }

        cloudSyncDebounceTask?.cancel()
        cloudSyncDebounceTask = nil
        isCloudSyncing = true
        hasPendingCloudSync = false

        let repo = self.repository
        let cloudURL = URL(fileURLWithPath: trimmedPath, isDirectory: true)
        let result = await Task.detached(priority: .utility) {
            CloudSyncService.performBidirectionalSync(
                localRepository: repo,
                cloudSyncDirectory: cloudURL
            )
        }.value

        isCloudSyncing = false
        lastCloudSyncResult = result

        if result.status == .synced || result.status == .upToDate {
            lastCloudSyncAt = result.syncedAt
            if persistPreferences {
                UserDefaults.standard.set(result.syncedAt, forKey: Self.lastCloudSyncAtDefaultsKey)
            }
        }

        if result.localDidChange {
            // 重新从本地磁盘加载合并后的 journal.json，不触发二次防抖同步
            load()
        }
        if result.status == .synced || result.status == .partial || result.localDidChange {
            photoReloadToken &+= 1
        }
        if result.logosPulled > 0 {
            BrandLogoCache.shared.reloadCustomLogos()
        }

        if manual {
            showToast(result.summaryText(isEnglish: L10n.isEnglish), isLoading: false)
        }

        if pendingFollowUpCloudSync {
            pendingFollowUpCloudSync = false
            scheduleDebouncedCloudSync()
        }

        return result
    }
}
