import Foundation
import ImageIO

// MARK: - PhotoInbox 受管队列模型与状态持久化

enum PhotoInboxSourceKind: String, Codable, Hashable, Sendable {
    case inbox
    case dropped

    var displayName: String {
        switch self {
        case .inbox: return L10n.t("收件箱原件", "PhotoInbox")
        case .dropped: return L10n.t("外部拖入", "Dropped")
        }
    }
}

enum PhotoInboxItemStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case pending
    case recognizing
    case needsReview
    case confirmed
    case skipped
    case boundPendingArchive
    case failed
    case archived

    var displayName: String {
        switch self {
        case .pending: return L10n.t("待识别", "Pending")
        case .recognizing: return L10n.t("识别中", "Recognizing")
        case .needsReview: return L10n.t("待复核", "Needs Review")
        case .confirmed: return L10n.t("已确认", "Confirmed")
        case .skipped: return L10n.t("已跳过", "Skipped")
        case .boundPendingArchive: return L10n.t("已绑定 · 待归档", "Bound · Archive Pending")
        case .failed: return L10n.t("失败", "Failed")
        case .archived: return L10n.t("已归档", "Archived")
        }
    }

    var isFinished: Bool {
        self == .archived || self == .skipped
    }
}

enum PhotoInboxMatchSource: String, Codable, Hashable, Sendable {
    case localOCR
    case aiContactSheet
    case aiSingleImage
    case manual

    var displayName: String {
        switch self {
        case .localOCR: return L10n.t("本地 OCR 初筛", "Local Vision OCR")
        case .aiContactSheet: return L10n.t("2×3 联系表 AI", "Contact Sheet AI")
        case .aiSingleImage: return L10n.t("单图复判 AI", "Single Photo AI")
        case .manual: return L10n.t("手动指定", "Manual")
        }
    }
}

struct PhotoInboxTargetSelection: Codable, Hashable, Sendable {
    var gearID: String
    var category: GearCategory
    var rawKeys: [String]
    var displayName: String
    var brand: String
    var model: String
    var canonicalKey: String

    static func from(item: GearItem) -> PhotoInboxTargetSelection {
        PhotoInboxTargetSelection(
            gearID: item.id,
            category: item.category,
            rawKeys: item.rawKeys.isEmpty ? [item.canonicalKey] : item.rawKeys.sorted(),
            displayName: item.canonicalDisplayName,
            brand: item.brand,
            model: item.model,
            canonicalKey: item.canonicalKey
        )
    }
}

struct PhotoInboxSuggestion: Codable, Hashable, Sendable {
    var source: PhotoInboxMatchSource
    var target: PhotoInboxTargetSelection?
    var reason: String
    /// 模型自报置信度仅作排序参考，不直接跳过人工复核
    var confidence: Double?
    var isAbstain: Bool = false
    var needsSingleCheck: Bool = false
    var ocrSnippets: [String] = []
}

struct PhotoInboxItem: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var sourceKind: PhotoInboxSourceKind
    var originalPath: String
    var originalFilename: String
    var originalSHA256: String
    var managedPhotoHash: String
    var status: PhotoInboxItemStatus
    var suggestion: PhotoInboxSuggestion?
    var manualSelection: PhotoInboxTargetSelection?
    /// 器材已有主图时默认 false（追加）；用户显式勾选后才替换主图
    var replaceExistingCover: Bool = false
    var errorMessage: String?
    var archivedPath: String?
    var enqueuedAt: String
    var updatedAt: String

    var effectiveSelection: PhotoInboxTargetSelection? {
        manualSelection ?? suggestion?.target
    }
}

struct PhotoInboxState: Codable, Equatable, Sendable {
    var version: Int = 1
    var items: [PhotoInboxItem] = []
    var updatedAt: String = ""
}

// MARK: - 归档与提交结果模型

enum PhotoInboxArchiveError: LocalizedError {
    case outsideInboxDirectory
    case sourceMissing(String)
    case sourceHashMismatch(filename: String)
    case tempCopyVerificationFailed
    case archiveFailed(String)

    var errorDescription: String? {
        switch self {
        case .outsideInboxDirectory:
            return L10n.t("原文件不在 PhotoInbox 目录中，已拒绝移动", "Original file is outside PhotoInbox; move refused")
        case .sourceMissing(let name):
            return L10n.t("原文件「\(name)」已不存在，无法自动归档", "Original file \"\(name)\" no longer exists")
        case .sourceHashMismatch(let name):
            return L10n.t(
                "原文件「\(name)」内容已被修改或替换（SHA-256 哈希不一致），已中止归档以防误移",
                "Original file \"\(name)\" was modified or replaced (SHA-256 mismatch); archiving aborted"
            )
        case .tempCopyVerificationFailed:
            return L10n.t("跨卷临时副本哈希校验失败，已保留原文件", "Cross-volume temporary copy failed SHA-256 verification; original preserved")
        case .archiveFailed(let reason):
            return L10n.t("归档移动失败：\(reason)", "Archive move failed: \(reason)")
        }
    }
}

enum PhotoInboxTargetValidation: Equatable {
    case valid(GearItem)
    case demotedToReview(reason: String)
}

struct PhotoInboxScanSummary: Equatable, Sendable {
    var addedCount: Int = 0
    var skippedExistingCount: Int = 0
    var failedCount: Int = 0
}

struct PhotoInboxCommitSummary: Equatable, Sendable {
    var committedCount: Int = 0
    var archivedCount: Int = 0
    var pendingArchiveCount: Int = 0
    var demotedForReviewCount: Int = 0
    var keptInPlaceCount: Int = 0
    var errorMessage: String? = nil
}

struct PhotoInboxRetryArchiveSummary: Equatable, Sendable {
    var archivedCount: Int = 0
    var stillPendingCount: Int = 0
}

// MARK: - PhotoInbox 本地队列与安全归档服务

final class PhotoInboxService: @unchecked Sendable {
    static let inboxFolderName = "PhotoInbox"
    static let processedFolderName = "已处理"
    static let stateFileName = "photo_inbox_state.json"
    static let stagingFolderName = ".photo_inbox_staged"

    let dataDirectoryURL: URL
    let inboxDirectoryURL: URL
    let processedDirectoryURL: URL
    let stateFileURL: URL
    let stagingDirectoryURL: URL
    let photoStorage: PhotoStorageService

    private let thumbCache = NSCache<NSString, CGImage>()

    init(dataDirectoryURL: URL, photoStorage: PhotoStorageService? = nil) {
        self.dataDirectoryURL = dataDirectoryURL
        self.inboxDirectoryURL = dataDirectoryURL.appendingPathComponent(Self.inboxFolderName, isDirectory: true)
        self.processedDirectoryURL = inboxDirectoryURL.appendingPathComponent(Self.processedFolderName, isDirectory: true)
        self.stateFileURL = dataDirectoryURL.appendingPathComponent(Self.stateFileName)
        self.stagingDirectoryURL = dataDirectoryURL.appendingPathComponent(Self.stagingFolderName, isDirectory: true)
        self.photoStorage = photoStorage ?? PhotoStorageService(dataDirectory: dataDirectoryURL)
        thumbCache.totalCostLimit = 24 * 1024 * 1024
    }

    // MARK: - 目录准备与状态持久化

    func ensureInboxDirectoryExists() throws {
        try FileManager.default.createDirectory(at: inboxDirectoryURL, withIntermediateDirectories: true)
    }

    func loadState() -> PhotoInboxState {
        guard FileManager.default.fileExists(atPath: stateFileURL.path),
              let data = try? Data(contentsOf: stateFileURL),
              var decoded = try? JSONDecoder().decode(PhotoInboxState.self, from: data),
              decoded.version == 1 else {
            return PhotoInboxState(version: 1, items: [], updatedAt: SyncTimestamp.nowISO8601())
        }
        // 重启恢复：将在运行中被中断的 `.recognizing` 状态重置为 `.pending`；已绑定·待归档项保持不变绝不重绑
        var normalized = false
        for idx in decoded.items.indices where decoded.items[idx].status == .recognizing {
            decoded.items[idx].status = .pending
            normalized = true
        }
        if normalized {
            try? saveState(decoded)
        }
        return decoded
    }

    func saveState(_ state: PhotoInboxState) throws {
        var toSave = state
        toSave.version = 1
        toSave.updatedAt = SyncTimestamp.nowISO8601()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(toSave)
        try JournalRepository.atomicWriteData(data, to: stateFileURL)
    }

    // MARK: - 受管副本存储与缩略图读取

    func stagedPhotoURL(hash: String) throws -> URL {
        guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return stagingDirectoryURL.appendingPathComponent(hash + ".jpg")
    }

    func storeStagedCopy(_ data: Data, hash: String) throws {
        let target = try stagedPhotoURL(hash: hash)
        guard !data.isEmpty, PhotoStorageService.digest(data) == hash else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try FileManager.default.createDirectory(at: stagingDirectoryURL, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: target.path) {
            try data.write(to: target, options: .atomic)
        }
    }

    func managedPhotoData(hash: String) throws -> Data {
        if let stagedURL = try? stagedPhotoURL(hash: hash),
           let data = try? Data(contentsOf: stagedURL),
           !data.isEmpty,
           PhotoStorageService.digest(data) == hash {
            return data
        }
        return try photoStorage.verifiedBytes(hash: hash)
    }

    func cachedPreviewThumbnail(hash: String, pixels: Int) -> CGImage? {
        let key = "\(hash)_\(pixels)" as NSString
        if let hit = thumbCache.object(forKey: key) {
            return hit
        }
        return photoStorage.cachedThumbnail(hash: hash, pixels: pixels)
    }

    func loadPreviewThumbnail(hash: String, pixels: Int = 260) async -> CGImage? {
        let key = "\(hash)_\(pixels)" as NSString
        if let hit = thumbCache.object(forKey: key) {
            return hit
        }
        return await Task.detached(priority: .utility) { [self] in
            if let data = try? managedPhotoData(hash: hash),
               let img = PhotoStorageService.decodeImage(from: data, maxPixels: pixels) {
                thumbCache.setObject(img, forKey: key, cost: img.bytesPerRow * img.height)
                return img
            }
            if let img = try? await photoStorage.thumbnail(hash: hash, pixels: pixels) {
                thumbCache.setObject(img, forKey: key, cost: img.bytesPerRow * img.height)
                return img
            }
            return nil
        }.value
    }

    func cleanupUnusedStagedCopies(keepingActiveItems items: [PhotoInboxItem]) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: stagingDirectoryURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return
        }
        let neededHashes = Set(
            items.filter { !$0.status.isFinished }.map(\.managedPhotoHash)
        )
        for file in files where file.pathExtension.lowercased() == "jpg" {
            let hash = file.deletingPathExtension().lastPathComponent
            if !neededHashes.contains(hash) {
                try? fm.removeItem(at: file)
            }
        }
    }

    // MARK: - 扫描 PhotoInbox/ 与拖入入队

    /// 扫描 `<dataDir>/PhotoInbox/`：跳过 `已处理/` 子目录、隐藏文件、`.tmp` 文件与非图片文件
    func listScannableInboxFiles() -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: inboxDirectoryURL.path),
              let entries = try? fm.contentsOfDirectory(
                at: inboxDirectoryURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey],
                options: []
              ) else {
            return []
        }

        return entries.filter { url in
            let name = url.lastPathComponent
            if name.hasPrefix(".") { return false }
            if name == Self.processedFolderName { return false }
            if url.pathExtension.lowercased() == "tmp" { return false }
            let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isHiddenKey])
            if vals?.isDirectory == true || vals?.isHidden == true { return false }
            guard vals?.isRegularFile != false else { return false }
            return PhotoInputHelper.allowedImageExtensions.contains(url.pathExtension.lowercased())
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    @discardableResult
    func scanInboxDirectory(into state: inout PhotoInboxState) throws -> PhotoInboxScanSummary {
        try ensureInboxDirectoryExists()
        let urls = listScannableInboxFiles()
        return try enqueueFiles(urls, sourceKind: .inbox, into: &state)
    }

    @discardableResult
    func enqueueFiles(
        _ urls: [URL],
        sourceKind: PhotoInboxSourceKind,
        into state: inout PhotoInboxState
    ) throws -> PhotoInboxScanSummary {
        var summary = PhotoInboxScanSummary()
        let nowISO = SyncTimestamp.nowISO8601()
        let standardizedInboxPrefix = inboxDirectoryURL.standardizedFileURL.path

        for rawURL in urls {
            let fileURL = rawURL.standardizedFileURL
            let name = fileURL.lastPathComponent
            if name.hasPrefix(".") || fileURL.pathExtension.lowercased() == "tmp" {
                continue
            }
            guard PhotoInputHelper.allowedImageExtensions.contains(fileURL.pathExtension.lowercased()) else {
                summary.failedCount += 1
                continue
            }

            // 若用户从 PhotoInbox/ 目录手动拖入图片，也准确归类为 `.inbox`（避免重复归档遗漏）
            let resolvedSourceKind: PhotoInboxSourceKind = {
                if sourceKind == .inbox { return .inbox }
                let parentPath = fileURL.deletingLastPathComponent().standardizedFileURL.path
                if parentPath == standardizedInboxPrefix {
                    return .inbox
                }
                return .dropped
            }()

            let scoped = fileURL.startAccessingSecurityScopedResource()
            defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }

            let originalBytes: Data
            let prepared: (hash: String, data: Data)
            do {
                originalBytes = try Data(contentsOf: fileURL)
                guard !originalBytes.isEmpty else {
                    summary.failedCount += 1
                    continue
                }
                prepared = try photoStorage.preparePhoto(data: originalBytes)
                try storeStagedCopy(prepared.data, hash: prepared.hash)
            } catch {
                summary.failedCount += 1
                continue
            }

            let originalHash = PhotoStorageService.digest(originalBytes)

            // 已在活跃队列中的相同原文件（同路径且同原始哈希）直接去重跳过
            let alreadyQueued = state.items.contains { existing in
                guard existing.status != .archived else { return false }
                return existing.originalPath == fileURL.path && existing.originalSHA256 == originalHash
            }
            if alreadyQueued {
                summary.skippedExistingCount += 1
                continue
            }

            // 若同一路径有 `.boundPendingArchive` 项（原文件被替换），不覆盖它，让独立重试检测哈希变化
            let hasPendingArchiveSamePath = state.items.contains { existing in
                existing.status == .boundPendingArchive && existing.originalPath == fileURL.path
            }
            if hasPendingArchiveSamePath {
                summary.skippedExistingCount += 1
                continue
            }

            let newItem = PhotoInboxItem(
                id: UUID().uuidString,
                sourceKind: resolvedSourceKind,
                originalPath: fileURL.path,
                originalFilename: name,
                originalSHA256: originalHash,
                managedPhotoHash: prepared.hash,
                status: .pending,
                suggestion: nil,
                manualSelection: nil,
                replaceExistingCover: false,
                errorMessage: nil,
                archivedPath: nil,
                enqueuedAt: nowISO,
                updatedAt: nowISO
            )
            state.items.append(newItem)
            summary.addedCount += 1
        }

        if summary.addedCount > 0 {
            try saveState(state)
        }
        return summary
    }

    @discardableResult
    func enqueueImageData(
        _ dataList: [(name: String, data: Data)],
        into state: inout PhotoInboxState
    ) throws -> PhotoInboxScanSummary {
        var summary = PhotoInboxScanSummary()
        let nowISO = SyncTimestamp.nowISO8601()

        for entry in dataList {
            guard !entry.data.isEmpty else {
                summary.failedCount += 1
                continue
            }
            let prepared: (hash: String, data: Data)
            do {
                prepared = try photoStorage.preparePhoto(data: entry.data)
                try storeStagedCopy(prepared.data, hash: prepared.hash)
            } catch {
                summary.failedCount += 1
                continue
            }
            let originalHash = PhotoStorageService.digest(entry.data)
            let alreadyQueued = state.items.contains { existing in
                guard existing.status != .archived else { return false }
                return existing.sourceKind == .dropped && existing.originalSHA256 == originalHash
            }
            if alreadyQueued {
                summary.skippedExistingCount += 1
                continue
            }
            let newItem = PhotoInboxItem(
                id: UUID().uuidString,
                sourceKind: .dropped,
                originalPath: "",
                originalFilename: entry.name,
                originalSHA256: originalHash,
                managedPhotoHash: prepared.hash,
                status: .pending,
                suggestion: nil,
                manualSelection: nil,
                replaceExistingCover: false,
                errorMessage: nil,
                archivedPath: nil,
                enqueuedAt: nowISO,
                updatedAt: nowISO
            )
            state.items.append(newItem)
            summary.addedCount += 1
        }

        if summary.addedCount > 0 {
            try saveState(state)
        }
        return summary
    }

    // MARK: - 提交前实时重验目标器材

    static func validateTarget(
        _ target: PhotoInboxTargetSelection,
        against catalog: GearCatalogSnapshot,
        photoAttachments: PhotoAttachments?
    ) -> PhotoInboxTargetValidation {
        let liveItems = catalog.items(for: target.category)
        let savedKeys = Set(target.rawKeys.isEmpty ? [target.canonicalKey] : target.rawKeys)
        let matches = liveItems.filter { !savedKeys.isDisjoint(with: $0.rawKeys) }

        guard !matches.isEmpty else {
            return .demotedToReview(
                reason: L10n.t("目标器材「\(target.displayName)」已不存在或被删除，请重新确认", "Target \"\(target.displayName)\" no longer exists; please review")
            )
        }

        guard matches.count == 1, let live = matches.first else {
            return .demotedToReview(
                reason: L10n.t("目标器材已拆分为 \(matches.count) 项存在歧义，请重新选择", "Target split into \(matches.count) ambiguous items; please reselect")
            )
        }

        let liveKeys = Set(live.rawKeys)
        let keysChanged = liveKeys != savedKeys
        let identityShifted = (live.id != target.gearID && live.canonicalKey != target.canonicalKey)
            || live.canonicalDisplayName != target.displayName
            || live.brand != target.brand
            || live.model != target.model

        if keysChanged && identityShifted {
            return .demotedToReview(
                reason: L10n.t(
                    "目标器材已合并或变更至「\(live.canonicalDisplayName)」，请复核后再提交",
                    "Target was merged or changed into \"\(live.canonicalDisplayName)\"; please review before committing"
                )
            )
        }

        if let attachments = photoAttachments,
           attachments.groupIDs(category: live.category, keys: live.rawKeys).count > 1 {
            return .demotedToReview(
                reason: L10n.t("目标器材存在多组未归并照片绑定，请复核后再提交", "Target has ambiguous photo groups; please review")
            )
        }

        return .valid(live)
    }

    // MARK: - 一键提交选中项（重验 + 一次性原子落盘 + 安全归档）

    @MainActor
    func commitConfirmedItems(
        in state: inout PhotoInboxState,
        store: JournalStore,
        forceCrossVolumeCopy: Bool = false
    ) -> PhotoInboxCommitSummary {
        var summary = PhotoInboxCommitSummary()
        let catalog = store.catalogSnapshot
        let currentAttachments = store.database.photoAttachments
        let nowISO = SyncTimestamp.nowISO8601()

        var validIndices: [(index: Int, liveGear: GearItem, jpegData: Data)] = []

        for idx in state.items.indices {
            guard state.items[idx].status == .confirmed else { continue }
            guard let selection = state.items[idx].effectiveSelection else {
                state.items[idx].status = .needsReview
                state.items[idx].errorMessage = L10n.t("未选择目标器材，已退回复核", "No target gear selected; returned to review")
                state.items[idx].updatedAt = nowISO
                summary.demotedForReviewCount += 1
                continue
            }

            switch Self.validateTarget(selection, against: catalog, photoAttachments: currentAttachments) {
            case .demotedToReview(let reason):
                state.items[idx].status = .needsReview
                state.items[idx].errorMessage = reason
                state.items[idx].updatedAt = nowISO
                summary.demotedForReviewCount += 1

            case .valid(let liveGear):
                do {
                    let jpegData = try managedPhotoData(hash: state.items[idx].managedPhotoHash)
                    validIndices.append((idx, liveGear, jpegData))
                } catch {
                    state.items[idx].status = .failed
                    state.items[idx].errorMessage = L10n.t("受管照片副本缺失或损坏，请重新导入", "Managed photo copy missing or corrupt; please re-import")
                    state.items[idx].updatedAt = nowISO
                }
            }
        }

        guard !validIndices.isEmpty else {
            try? saveState(state)
            return summary
        }

        let bindings: [GearPhotoBatchBinding] = validIndices.map { entry in
            let item = state.items[entry.index]
            return GearPhotoBatchBinding(
                item: entry.liveGear,
                hash: item.managedPhotoHash,
                jpegData: entry.jpegData,
                replaceExistingCover: item.replaceExistingCover
            )
        }

        switch store.commitGearPhotoBindings(bindings) {
        case .failure(let error):
            summary.errorMessage = error.localizedDescription
            try? saveState(state)
            return summary

        case .success:
            summary.committedCount = validIndices.count
            for entry in validIndices {
                let idx = entry.index
                state.items[idx].errorMessage = nil
                state.items[idx].updatedAt = nowISO

                if state.items[idx].sourceKind == .dropped {
                    // 外部拖入原件留在原处不动
                    state.items[idx].status = .archived
                    state.items[idx].archivedPath = nil
                    summary.keptInPlaceCount += 1
                } else {
                    do {
                        let archivedURL = try archiveInboxFile(
                            originalPath: state.items[idx].originalPath,
                            originalSHA256: state.items[idx].originalSHA256,
                            forceCrossVolumeCopy: forceCrossVolumeCopy
                        )
                        state.items[idx].status = .archived
                        state.items[idx].archivedPath = archivedURL.path
                        state.items[idx].errorMessage = nil
                        summary.archivedCount += 1
                    } catch {
                        // 绑定已成功，仅移动失败 -> 标为「已绑定 · 待归档」，支持独立重试
                        state.items[idx].status = .boundPendingArchive
                        state.items[idx].errorMessage = error.localizedDescription
                        summary.pendingArchiveCount += 1
                    }
                }
            }

            try? saveState(state)
            cleanupUnusedStagedCopies(keepingActiveItems: state.items)
            return summary
        }
    }

    // MARK: - 独立重试归档（绝不重复识别或重复绑定）

    @discardableResult
    func retryPendingArchives(
        itemIDs: Set<String>? = nil,
        in state: inout PhotoInboxState,
        forceCrossVolumeCopy: Bool = false
    ) -> PhotoInboxRetryArchiveSummary {
        var summary = PhotoInboxRetryArchiveSummary()
        let nowISO = SyncTimestamp.nowISO8601()

        for idx in state.items.indices {
            guard state.items[idx].status == .boundPendingArchive else { continue }
            if let filter = itemIDs, !filter.contains(state.items[idx].id) { continue }

            if state.items[idx].sourceKind == .dropped {
                state.items[idx].status = .archived
                state.items[idx].errorMessage = nil
                state.items[idx].updatedAt = nowISO
                summary.archivedCount += 1
                continue
            }

            do {
                let archivedURL = try archiveInboxFile(
                    originalPath: state.items[idx].originalPath,
                    originalSHA256: state.items[idx].originalSHA256,
                    forceCrossVolumeCopy: forceCrossVolumeCopy
                )
                state.items[idx].status = .archived
                state.items[idx].archivedPath = archivedURL.path
                state.items[idx].errorMessage = nil
                state.items[idx].updatedAt = nowISO
                summary.archivedCount += 1
            } catch {
                state.items[idx].errorMessage = error.localizedDescription
                state.items[idx].updatedAt = nowISO
                summary.stillPendingCount += 1
            }
        }

        try? saveState(state)
        cleanupUnusedStagedCopies(keepingActiveItems: state.items)
        return summary
    }

    // MARK: - 安全归档核心实现

    /// 仅移动 `PhotoInbox/` 内的原件至 `PhotoInbox/已处理/`：
    /// 1. 校验源文件严格位于 `PhotoInbox/` 内且尚未归档；
    /// 2. 移动前复核原始字节 SHA-256 未变；
    /// 3. 同名冲突时加短哈希或序号保留两份、绝不覆盖；
    /// 4. 跨卷严格执行：目标临时副本 → 校验原始哈希 → 原子改名 → 删除源文件。
    func archiveInboxFile(
        originalPath: String,
        originalSHA256: String,
        forceCrossVolumeCopy: Bool = false
    ) throws -> URL {
        let fm = FileManager.default
        let sourceURL = URL(fileURLWithPath: originalPath).standardizedFileURL
        let inboxStd = inboxDirectoryURL.standardizedFileURL
        let processedStd = processedDirectoryURL.standardizedFileURL

        guard sourceURL.deletingLastPathComponent().path == inboxStd.path,
              !sourceURL.path.hasPrefix(processedStd.path + "/") else {
            throw PhotoInboxArchiveError.outsideInboxDirectory
        }

        guard fm.fileExists(atPath: sourceURL.path) else {
            throw PhotoInboxArchiveError.sourceMissing(sourceURL.lastPathComponent)
        }

        let currentBytes: Data
        do {
            currentBytes = try Data(contentsOf: sourceURL)
        } catch {
            throw PhotoInboxArchiveError.archiveFailed(error.localizedDescription)
        }

        guard PhotoStorageService.digest(currentBytes) == originalSHA256 else {
            throw PhotoInboxArchiveError.sourceHashMismatch(filename: sourceURL.lastPathComponent)
        }

        do {
            try fm.createDirectory(at: processedStd, withIntermediateDirectories: true)
        } catch {
            throw PhotoInboxArchiveError.archiveFailed(error.localizedDescription)
        }

        let destinationURL = uniqueArchiveDestination(
            filename: sourceURL.lastPathComponent,
            sha256: originalSHA256,
            in: processedStd
        )

        let sameVolume: Bool = {
            guard !forceCrossVolumeCopy else { return false }
            let srcVol = try? sourceURL.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
            let dstVol = try? processedStd.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
            guard let s = srcVol, let d = dstVol else { return false }
            return s.isEqual(d)
        }()

        if sameVolume {
            do {
                try fm.moveItem(at: sourceURL, to: destinationURL)
                return destinationURL
            } catch {
                throw PhotoInboxArchiveError.archiveFailed(error.localizedDescription)
            }
        } else {
            // 跨卷安全流：目标临时副本 → 落盘刷写 → 回读校验原始哈希 → 原子改名 → 删除源文件
            let tempURL = processedStd.appendingPathComponent(".archive_\(UUID().uuidString).tmp")
            do {
                try currentBytes.write(to: tempURL, options: [.withoutOverwriting])
                if let handle = try? FileHandle(forWritingTo: tempURL) {
                    try? handle.synchronize()
                    try? handle.close()
                }
                let verifiedCopy = try Data(contentsOf: tempURL)
                guard PhotoStorageService.digest(verifiedCopy) == originalSHA256 else {
                    try? fm.removeItem(at: tempURL)
                    throw PhotoInboxArchiveError.tempCopyVerificationFailed
                }

                // 再次确保目标路径未被并发占用，moveItem 在目标存在时会抛错绝不覆盖
                let finalDest = uniqueArchiveDestination(
                    filename: sourceURL.lastPathComponent,
                    sha256: originalSHA256,
                    in: processedStd
                )
                try fm.moveItem(at: tempURL, to: finalDest)
                try fm.removeItem(at: sourceURL)
                return finalDest
            } catch let archiveErr as PhotoInboxArchiveError {
                try? fm.removeItem(at: tempURL)
                throw archiveErr
            } catch {
                try? fm.removeItem(at: tempURL)
                throw PhotoInboxArchiveError.archiveFailed(error.localizedDescription)
            }
        }
    }

    func uniqueArchiveDestination(filename: String, sha256: String, in directory: URL) -> URL {
        let fm = FileManager.default
        let direct = directory.appendingPathComponent(filename)
        if !fm.fileExists(atPath: direct.path) {
            return direct
        }

        let nsName = filename as NSString
        let ext = nsName.pathExtension
        let stem = nsName.deletingPathExtension
        let shortHash = String(sha256.prefix(8))

        let withHashName = ext.isEmpty ? "\(stem)_\(shortHash)" : "\(stem)_\(shortHash).\(ext)"
        let withHashURL = directory.appendingPathComponent(withHashName)
        if !fm.fileExists(atPath: withHashURL.path) {
            return withHashURL
        }

        var counter = 2
        while true {
            let numbered = ext.isEmpty ? "\(stem)_\(shortHash)_\(counter)" : "\(stem)_\(shortHash)_\(counter).\(ext)"
            let candidate = directory.appendingPathComponent(numbered)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }
}
