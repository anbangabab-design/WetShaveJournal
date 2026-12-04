import Foundation
import AppKit

// MARK: - 更新状态机与下载管理器

@MainActor
final class UpdateService: NSObject, ObservableObject {
    nonisolated static let githubRepo = "anbangabab-design/WetShaveJournal"

    static let shared = UpdateService()

    private static let autoCheckDefaultsKey = "WetShaveJournal.Update.AutoCheckOnLaunch"
    private static let ignoredVersionDefaultsKey = "WetShaveJournal.Update.IgnoredVersion"

    @Published var isChecking: Bool = false
    @Published var availableRelease: GitHubReleaseInfo? = nil
    @Published var downloadState: UpdateDownloadState = .idle

    @Published var statusMessage: String? = nil
    @Published var statusIsError: Bool = false
    @Published var statusIsUpToDate: Bool = false
    @Published var menuAlertMessage: String? = nil
    @Published var inPlaceFallbackNotice: String? = nil
    @Published var startupUpdateNotice: StartupUpdateNotice? = nil

    @Published var autoCheckOnLaunch: Bool {
        didSet {
            guard persistPreferences else { return }
            UserDefaults.standard.set(autoCheckOnLaunch, forKey: Self.autoCheckDefaultsKey)
        }
    }

    @Published var ignoredVersion: String {
        didSet {
            guard persistPreferences else { return }
            UserDefaults.standard.set(ignoredVersion, forKey: Self.ignoredVersionDefaultsKey)
        }
    }

    private let transport: UpdateNetworkTransport
    private let currentVersionProvider: () -> String
    private let installerOpener: @MainActor (URL) async -> Bool
    private let applicationTerminator: @MainActor () -> Void
    private let downloadsDirectoryProvider: () -> URL
    private let inPlaceEligibilityProvider: () -> InPlaceUpdateEligibility
    private let publisherPublicKeyProvider: () -> String
    private let inPlaceStager: @MainActor (URL, String, String, URL) async -> Result<(stagedAppURL: URL, stagingRootURL: URL), UpdateInstallerError>
    private let helperLauncher: @MainActor (URL, URL) throws -> Void
    private let updateBaseDirectoryProvider: () throws -> URL
    private let sheetDismissTimeoutNanoseconds: UInt64
    private let persistPreferences: Bool

    private var hasPerformedLaunchCheck: Bool = false
    private var hasHandledStartupConfirmation: Bool = false
    private var downloadPreparationTask: Task<Void, Never>?
    private var installerOpeningTask: Task<Bool, Never>?
    private var downloadSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var activeDownloadRelease: GitHubReleaseInfo?
    private var activeDownloadAsset: GitHubReleaseAsset?
    private var activeStagingURL: URL?
    private var activeStagedAppCleanupURL: URL?
    private var shouldQuitAfterOpening: (() -> Bool)?
    private var quitAfterSheetDismissal: (() -> Void)?
    private var sheetEndObserver: NSObjectProtocol?
    private var sheetDismissTimeoutTask: Task<Void, Never>?
    private var awaitingAppKitSheetEnd: Bool = false
    private var pendingPreparedRelease: GitHubReleaseInfo?

    var canPerformInPlaceUpdate: Bool {
        if case .eligible = inPlaceEligibilityProvider() {
            return true
        }
        return false
    }

    init(
        transport: UpdateNetworkTransport = URLSessionUpdateTransport(),
        currentVersionProvider: @escaping () -> String = { AppMetadata.version },
        installerOpener: @escaping @MainActor (URL) async -> Bool = { await UpdateService.openInstaller($0) },
        applicationTerminator: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) },
        downloadsDirectoryProvider: @escaping () -> URL = {
            FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads", isDirectory: true)
        },
        inPlaceEligibilityProvider: @escaping () -> InPlaceUpdateEligibility = { InPlaceUpdateCore.evaluateEligibility() },
        publisherPublicKeyProvider: @escaping () -> String = { UpdateSecurityPolicy.embeddedPublisherPublicKeyBase64 },
        inPlaceStager: @escaping @MainActor (URL, String, String, URL) async -> Result<(stagedAppURL: URL, stagingRootURL: URL), UpdateInstallerError> = { dmgURL, version, txID, baseDir in
            await InPlaceUpdateCore.stageAppFromDMG(dmgURL: dmgURL, expectedVersion: version, transactionID: txID, baseDirectory: baseDir)
        },
        helperLauncher: @escaping @MainActor (URL, URL) throws -> Void = { helperURL, txURL in
            try InPlaceUpdateCore.launchBundledHelper(helperURL: helperURL, transactionURL: txURL)
        },
        updateBaseDirectoryProvider: @escaping () throws -> URL = {
            try InPlaceUpdateCore.privateUpdateBaseDirectory()
        },
        sheetDismissTimeoutNanoseconds: UInt64 = 1_200_000_000,
        persistPreferences: Bool = true
    ) {
        self.transport = transport
        self.currentVersionProvider = currentVersionProvider
        self.installerOpener = installerOpener
        self.applicationTerminator = applicationTerminator
        self.downloadsDirectoryProvider = downloadsDirectoryProvider
        self.inPlaceEligibilityProvider = inPlaceEligibilityProvider
        self.publisherPublicKeyProvider = publisherPublicKeyProvider
        self.inPlaceStager = inPlaceStager
        self.helperLauncher = helperLauncher
        self.updateBaseDirectoryProvider = updateBaseDirectoryProvider
        self.sheetDismissTimeoutNanoseconds = sheetDismissTimeoutNanoseconds
        self.persistPreferences = persistPreferences

        if persistPreferences {
            let defaults = UserDefaults.standard
            if defaults.object(forKey: Self.autoCheckDefaultsKey) != nil {
                self.autoCheckOnLaunch = defaults.bool(forKey: Self.autoCheckDefaultsKey)
            } else {
                self.autoCheckOnLaunch = true
            }
            self.ignoredVersion = defaults.string(forKey: Self.ignoredVersionDefaultsKey) ?? ""
        } else {
            self.autoCheckOnLaunch = false
            self.ignoredVersion = ""
        }
        super.init()
    }

    /// 冷启动时确认并回写更新健康回执、消费上一次更新结果（成功/自动回滚提醒）
    func handleStartupConfirmationIfNeeded() -> StartupUpdateNotice? {
        guard !hasHandledStartupConfirmation else { return nil }
        hasHandledStartupConfirmation = true
        let baseDir = try? updateBaseDirectoryProvider()
        let notice = InPlaceUpdateCore.handleStartupConfirmationAndOutcomes(
            currentVersion: currentVersionProvider(),
            baseDirectory: baseDir
        )
        startupUpdateNotice = notice
        return notice
    }

    // MARK: - 冷启动静默检查

    func performSilentLaunchCheckIfEnabled() async {
        guard !hasPerformedLaunchCheck else { return }
        hasPerformedLaunchCheck = true
        guard autoCheckOnLaunch else { return }

        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard !Task.isCancelled else { return }
        await checkForUpdates(manual: false, presentAlertOnNoUpdate: false)
    }

    // MARK: - 检查更新（API 主流程 + 独立 HTML 降级）

    func checkForUpdates(manual: Bool, presentAlertOnNoUpdate: Bool = false) async {
        guard !isChecking, !downloadState.isBusy, quitAfterSheetDismissal == nil else { return }
        isChecking = true
        if manual {
            statusMessage = nil
            statusIsError = false
            statusIsUpToDate = false
        }
        defer { isChecking = false }

        let release: GitHubReleaseInfo
        do {
            release = try await fetchLatestReleaseViaAPI()
        } catch let apiError {
            if case UpdateFetchError.prereleaseOnly = apiError {
                // 最新 Release 明确为预发布版本：按已是最新处理，不降级强行推送预发布版
                presentUpToDateIfManual(manual: manual, presentAlert: presentAlertOnNoUpdate)
                return
            }

            let shouldFallback: Bool
            switch apiError {
            case UpdateFetchError.httpStatus, UpdateFetchError.invalidResponse, UpdateFetchError.noReleases:
                shouldFallback = true
            default:
                shouldFallback = false
            }

            if shouldFallback {
                do {
                    release = try await fetchLatestReleaseViaWebFallback()
                } catch {
                    if manual {
                        handleCheckFailure(error.localizedDescription, presentAlert: presentAlertOnNoUpdate)
                    }
                    return
                }
            } else {
                if manual {
                    handleCheckFailure(apiError.localizedDescription, presentAlert: presentAlertOnNoUpdate)
                }
                return
            }
        }

        guard !downloadState.isBusy, quitAfterSheetDismissal == nil else { return }
        let currentVersion = currentVersionProvider()
        if UpdateReleaseParser.isNewerVersion(release.version, than: currentVersion) {
            if !manual && release.version == ignoredVersion {
                return
            }
            downloadState = .idle
            availableRelease = release
            if manual {
                statusIsError = false
                statusIsUpToDate = false
                statusMessage = L10n.t(
                    "发现新版本 v\(release.version)",
                    "Update available: v\(release.version)"
                )
            }
        } else {
            presentUpToDateIfManual(manual: manual, presentAlert: presentAlertOnNoUpdate)
        }
    }

    private func presentUpToDateIfManual(manual: Bool, presentAlert: Bool) {
        guard manual else { return }
        let currentVersion = currentVersionProvider()
        let msg = L10n.t(
            "当前已是最新版本（v\(currentVersion)）",
            "You're up to date (v\(currentVersion))"
        )
        statusIsError = false
        statusIsUpToDate = true
        statusMessage = msg
        if presentAlert {
            menuAlertMessage = msg
        }
    }

    func fetchLatestReleaseViaAPI() async throws -> GitHubReleaseInfo {
        let endpoint = "https://api.github.com/repos/\(Self.githubRepo)/releases/latest"
        var release = try await fetchAPIRelease(endpoint: endpoint)
        if !release.hasTrustedDigest,
           let asset = release.matchedAsset,
           let shaHex = await fetchSHA256FromReleaseChecksums(
               tagName: release.tagName,
               assetName: asset.name
           ) {
            let enriched = GitHubReleaseAsset(
                name: asset.name,
                browserDownloadURL: asset.browserDownloadURL,
                size: asset.size,
                digest: "sha256:\(shaHex)"
            )
            release = release.withMatchedAsset(enriched)
        }
        return release
    }

    func fetchReleaseByTagViaAPI(tagName: String) async throws -> GitHubReleaseInfo {
        let encodedTag = tagName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? tagName
        let endpoint = "https://api.github.com/repos/\(Self.githubRepo)/releases/tags/\(encodedTag)"
        return try await fetchAPIRelease(endpoint: endpoint)
    }

    /// 从同一 Release 的 SHA256SUMS.txt 下载、校验 Ed25519 发布者签名并解析目标安装包 SHA-256
    func fetchSignedChecksumsFromRelease(
        tagName: String,
        assetName: String,
        candidateAssets: [GitHubReleaseAsset] = []
    ) async -> SignedChecksumsVerification? {
        let candidateURL: URL? = candidateAssets.compactMap { asset -> URL? in
            guard asset.name.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(UpdateSecurityPolicy.checksumsAssetFileName) == .orderedSame,
                  let url = URL(string: asset.browserDownloadURL),
                  UpdateSecurityPolicy.isSameReleaseChecksumsURL(url, tagName: tagName, repo: Self.githubRepo) else {
                return nil
            }
            return url
        }.first

        guard let checksumsURL = candidateURL
            ?? UpdateSecurityPolicy.releaseChecksumsURL(tagName: tagName, repo: Self.githubRepo),
              UpdateSecurityPolicy.isAllowedReleaseAssetURL(checksumsURL, repo: Self.githubRepo) else {
            return nil
        }

        var req = URLRequest(url: checksumsURL, timeoutInterval: 15)
        req.setValue("text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("WetShaveJournal/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await transport.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !data.isEmpty,
              data.count <= UpdateSecurityPolicy.maxChecksumsFileBytes else {
            return nil
        }
        if let finalURL = http.url,
           !UpdateSecurityPolicy.isAllowedDownloadRedirectURL(finalURL, repo: Self.githubRepo) {
            return nil
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return UpdateSecurityPolicy.verifySignedSHA256Sums(
            text,
            tagName: tagName,
            matchingFileName: assetName,
            publicKeyBase64: publisherPublicKeyProvider()
        )
    }

    /// 从同一 Release 的 SHA256SUMS.txt 下载并解析目标安装包对应的 64 位小写 SHA-256
    func fetchSHA256FromReleaseChecksums(
        tagName: String,
        assetName: String,
        candidateAssets: [GitHubReleaseAsset] = []
    ) async -> String? {
        guard let result = await fetchSignedChecksumsFromRelease(
            tagName: tagName,
            assetName: assetName,
            candidateAssets: candidateAssets
        ) else {
            return nil
        }
        switch result {
        case .verified(let sha): return sha
        case .unsigned(let sha): return sha
        case .invalidSignature: return nil
        }
    }

    private func fetchAPIRelease(endpoint: String) async throws -> GitHubReleaseInfo {
        let url = try EndpointSecurityValidator.validatedURL(
            endpoint,
            allowLocalHTTP: false,
            contextLabel: "GitHub Releases API"
        )
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("WetShaveJournal/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await transport.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw UpdateFetchError.invalidResponse(L10n.t("服务器响应无效", "Invalid server response"))
        }
        if http.statusCode == 404 {
            throw UpdateFetchError.noReleases
        }
        guard http.statusCode == 200 else {
            throw UpdateFetchError.httpStatus(http.statusCode)
        }
        return try UpdateReleaseParser.decodeAPIRelease(data, repo: Self.githubRepo)
    }

    func fetchLatestReleaseViaWebFallback() async throws -> GitHubReleaseInfo {
        let latestURL = try EndpointSecurityValidator.validatedURL(
            "https://github.com/\(Self.githubRepo)/releases/latest",
            allowLocalHTTP: false,
            contextLabel: "GitHub Releases"
        )
        var pageReq = URLRequest(url: latestURL, timeoutInterval: 15)
        pageReq.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        pageReq.setValue("WetShaveJournal/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")

        let (pageData, pageResp) = try await transport.data(for: pageReq)
        guard let http = pageResp as? HTTPURLResponse else {
            throw UpdateFetchError.invalidResponse(L10n.t("网页通道响应无效", "Invalid response from GitHub web"))
        }
        if http.statusCode == 404 {
            throw UpdateFetchError.noReleases
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateFetchError.httpStatus(http.statusCode)
        }

        guard let finalURL = pageResp.url,
              let rawTag = UpdateWebFallbackParser.extractTagFromReleaseURL(finalURL, repo: Self.githubRepo) else {
            throw UpdateFetchError.noReleases
        }

        let normalizedVersion = UpdateReleaseParser.normalizeVersion(rawTag)
        guard !normalizedVersion.isEmpty else {
            throw UpdateFetchError.noReleases
        }
        if UpdateReleaseParser.isPrereleaseVersion(normalizedVersion) {
            throw UpdateFetchError.prereleaseOnly
        }

        let pageHTML = String(data: pageData, encoding: .utf8) ?? ""
        let extractedNotes = UpdateWebFallbackParser.extractReleaseNotesFromHTML(pageHTML)

        var assets: [GitHubReleaseAsset] = []
        let encodedTag = rawTag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? rawTag
        let assetsEndpoint = "https://github.com/\(Self.githubRepo)/releases/expanded_assets/\(encodedTag)"
        if let assetsURL = EndpointSecurityValidator.validate(assetsEndpoint, allowLocalHTTP: false).url {
            var assetsReq = URLRequest(url: assetsURL, timeoutInterval: 15)
            assetsReq.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
            assetsReq.setValue("WetShaveJournal/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")
            if let (assetsData, assetsResp) = try? await transport.data(for: assetsReq),
               let assetsHTTP = assetsResp as? HTTPURLResponse,
               (200...299).contains(assetsHTTP.statusCode),
               let assetsHTML = String(data: assetsData, encoding: .utf8) {
                assets = UpdateWebFallbackParser.extractAssetsFromExpandedHTML(assetsHTML, repo: Self.githubRepo)
            }
        }

        var matchedAsset = UpdateReleaseParser.selectPreferredAsset(
            from: assets,
            expectedVersion: normalizedVersion,
            repo: Self.githubRepo
        )
        if let asset = matchedAsset,
           asset.expectedSHA256Hex == nil,
           let shaHex = await fetchSHA256FromReleaseChecksums(
               tagName: rawTag,
               assetName: asset.name,
               candidateAssets: assets
           ) {
            matchedAsset = GitHubReleaseAsset(
                name: asset.name,
                browserDownloadURL: asset.browserDownloadURL,
                size: asset.size,
                digest: "sha256:\(shaHex)"
            )
        }
        let downloadURL = matchedAsset.flatMap { URL(string: $0.browserDownloadURL) }

        return GitHubReleaseInfo(
            tagName: rawTag,
            version: normalizedVersion,
            title: rawTag,
            body: extractedNotes,
            htmlURL: finalURL,
            matchedAsset: matchedAsset,
            downloadURL: downloadURL,
            isPrerelease: false,
            isFromWebFallback: true
        )
    }

    private func handleCheckFailure(_ reason: String, presentAlert: Bool) {
        let msg = L10n.t("检查更新失败：\(reason)", "Update check failed: \(reason)")
        statusIsError = true
        statusIsUpToDate = false
        statusMessage = msg
        if presentAlert {
            menuAlertMessage = msg
        }
    }

    // MARK: - 忽略版本 & 下载状态控制

    func ignoreVersion(_ version: String) {
        cancelDownload()
        ignoredVersion = version
        availableRelease = nil
    }

    func clearIgnoredVersion() {
        ignoredVersion = ""
    }

    func dismissSheet() {
        cancelDownload()
        inPlaceFallbackNotice = nil
        availableRelease = nil
    }

    func updateSheetDidDismiss() {
        guard quitAfterSheetDismissal != nil else {
            cancelDownload()
            return
        }
        // 若正在监听具体 AppKit 窗口的 didEndSheetNotification，由通知与非模态复核后统一执行；否则立即执行（兼容无窗单元测试）
        if !awaitingAppKitSheetEnd {
            completePendingQuitIfReady()
        }
    }

    private func completePendingQuitIfReady() {
        guard let quit = quitAfterSheetDismissal else { return }
        if NSApplication.shared.windows.contains(where: { $0.attachedSheet != nil }) || NSApplication.shared.modalWindow != nil {
            return
        }
        clearSheetDismissWaiters()
        quitAfterSheetDismissal = nil
        quit()
    }

    private func clearSheetDismissWaiters() {
        awaitingAppKitSheetEnd = false
        sheetDismissTimeoutTask?.cancel()
        sheetDismissTimeoutTask = nil
        if let observer = sheetEndObserver {
            NotificationCenter.default.removeObserver(observer)
            sheetEndObserver = nil
        }
    }

    /// 启动安全下载：禁止并行重复下载；若缺少可信 SHA-256（如网页降级）先尝试通过 API 或同 Release 的 SHA256SUMS.txt 恢复摘要，仍缺失则阻止自动打开并引导前往 Release 页
    @discardableResult
    func startDownload(for release: GitHubReleaseInfo, shouldQuitAfterOpening: @escaping () -> Bool) -> Task<Void, Never>? {
        guard !downloadState.isBusy, quitAfterSheetDismissal == nil else { return nil }
        inPlaceFallbackNotice = nil
        downloadState = .preparing

        downloadPreparationTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let effectiveRelease = await self.resolveTrustedReleaseForDownload(release)
            guard !Task.isCancelled else { return }
            self.downloadPreparationTask = nil
            self.beginDownload(for: effectiveRelease, shouldQuitAfterOpening: shouldQuitAfterOpening)
        }
        return downloadPreparationTask
    }

    /// 下载前补全可信 SHA-256 摘要：优先尝试 GitHub API，失败或无 digest 时自动从同一 Release 下载 SHA256SUMS.txt 解析
    func resolveTrustedReleaseForDownload(_ release: GitHubReleaseInfo) async -> GitHubReleaseInfo {
        var effectiveRelease = release
        if !effectiveRelease.hasTrustedDigest {
            // 1. 优先通过 GitHub API 按 tag 恢复官方 digest 与精确文件大小（S02）
            if let apiRecovered = try? await fetchReleaseByTagViaAPI(tagName: release.tagName) {
                if apiRecovered.hasTrustedDigest {
                    effectiveRelease = apiRecovered
                } else if let currentAsset = effectiveRelease.matchedAsset,
                          let apiAsset = apiRecovered.matchedAsset,
                          currentAsset.size == 0,
                          apiAsset.size > 0,
                          apiAsset.name.caseInsensitiveCompare(currentAsset.name) == .orderedSame {
                    effectiveRelease = apiRecovered
                }
            }
        }

        if !Task.isCancelled, !effectiveRelease.hasTrustedDigest,
           let asset = effectiveRelease.matchedAsset,
           let shaHex = await fetchSHA256FromReleaseChecksums(
               tagName: effectiveRelease.tagName,
               assetName: asset.name
           ) {
            let enrichedAsset = GitHubReleaseAsset(
                name: asset.name,
                browserDownloadURL: asset.browserDownloadURL,
                size: asset.size,
                digest: "sha256:\(shaHex)"
            )
            effectiveRelease = effectiveRelease.withMatchedAsset(enrichedAsset)
        }

        if !Task.isCancelled, effectiveRelease != release, availableRelease?.version == effectiveRelease.version {
            availableRelease = effectiveRelease
        }
        return effectiveRelease
    }

    private func beginDownload(for effectiveRelease: GitHubReleaseInfo, shouldQuitAfterOpening: @escaping () -> Bool) {
        guard let asset = effectiveRelease.matchedAsset,
              let url = effectiveRelease.downloadURL else {
            downloadState = .failed(L10n.t("未找到适配当前架构的安装包，请前往官方 Release 页面下载", "No compatible installer found; please download from the official Release page."))
            return
        }

        guard UpdateSecurityPolicy.isAllowedReleaseAssetURL(url, repo: Self.githubRepo) else {
            downloadState = .failed(UpdateVerificationError.unauthorizedSourceURL(url.host ?? url.absoluteString).localizedDescription)
            return
        }

        guard UpdateSecurityPolicy.isAllowedAssetFileName(asset.name, expectedVersion: effectiveRelease.version) else {
            downloadState = .failed(UpdateVerificationError.invalidAssetFile(asset.name).localizedDescription)
            return
        }

        guard asset.expectedSHA256Hex != nil else {
            downloadState = .failed(UpdateVerificationError.missingDigest.localizedDescription)
            return
        }

        activeDownloadRelease = effectiveRelease
        activeDownloadAsset = asset
        self.shouldQuitAfterOpening = shouldQuitAfterOpening
        downloadState = .downloading(progress: 0, downloadedBytes: 0, totalBytes: max(0, asset.size))

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        downloadSession = session

        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue("WetShaveJournal/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")

        let task = session.downloadTask(with: req)
        task.taskDescription = asset.name
        activeDownloadTask = task
        task.resume()
    }

    func cancelDownload() {
        downloadPreparationTask?.cancel()
        downloadPreparationTask = nil
        installerOpeningTask?.cancel()
        installerOpeningTask = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        downloadSession?.invalidateAndCancel()
        downloadSession = nil
        activeDownloadRelease = nil
        activeDownloadAsset = nil
        pendingPreparedRelease = nil
        shouldQuitAfterOpening = nil
        clearSheetDismissWaiters()
        quitAfterSheetDismissal = nil
        cleanupStagingFile()
        if downloadState.isBusy {
            downloadState = .idle
        }
    }

    private func cleanupStagingFile() {
        if let staging = activeStagingURL {
            try? FileManager.default.removeItem(at: staging)
            activeStagingURL = nil
        }
        if let stagedAppRoot = activeStagedAppCleanupURL {
            try? FileManager.default.removeItem(at: stagedAppRoot)
            activeStagedAppCleanupURL = nil
        }
    }

    private static func openInstaller(_ url: URL) async -> Bool {
        guard url.pathExtension.lowercased() == "dmg" else { return NSWorkspace.shared.open(url) }
        let attachment = await NotesSyncService.runProcess(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["attach", "-readonly", "-noautoopen", "-plist", url.path],
            timeoutSeconds: 60
        )
        guard !Task.isCancelled, case .success(let output) = attachment,
              let plist = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil),
              let dictionary = plist as? [String: Any],
              let entities = dictionary["system-entities"] as? [[String: Any]] else { return false }

        let volumes = entities.compactMap { $0["mount-point"] as? String }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard let installerVolume = volumes.first(where: { volume in
            FileManager.default.fileExists(atPath: volume.appendingPathComponent("WetShaveJournal.app").path)
                || FileManager.default.fileExists(atPath: volume.appendingPathComponent("湿剃日记.app").path)
        }) else { return false }
        return NSWorkspace.shared.open(installerVolume)
    }

    /// 校验发布者身份（Ed25519）并尝试原地原子更新；不具备条件时自动保留已校验 DMG 并优雅降级为打开 DMG 窗口
    private func presentInstaller(
        at fileURL: URL,
        sha256Hex: String,
        release: GitHubReleaseInfo? = nil,
        shouldQuitAfterOpening: (() -> Bool)?
    ) async {
        let effectiveRelease = release ?? pendingPreparedRelease ?? availableRelease
        pendingPreparedRelease = effectiveRelease

        if shouldQuitAfterOpening?() == false {
            downloadState = .waitingForBackgroundWork(fileURL: fileURL, sha256Hex: sha256Hex, installerOpened: false)
            return
        }

        // 若目标环境支持原地原子替换（可写 + APFS RENAME_SWAP + 内置 Helper）且已配置自动退出：
        // 必须先通过独立的 Ed25519 发布者签名校验，再静默解包与完整性复核
        if let shouldQuitAfterOpening,
           fileURL.pathExtension.lowercased() == "dmg",
           let rel = effectiveRelease,
           case let .eligible(targetAppURL, helperURL) = inPlaceEligibilityProvider() {
            let assetName = rel.matchedAsset?.name ?? fileURL.lastPathComponent
            if let signedCheck = await fetchSignedChecksumsFromRelease(tagName: rel.tagName, assetName: assetName) {
                switch signedCheck {
                case .invalidSignature:
                    downloadState = .failed(L10n.t(
                        "发布者 Ed25519 签名校验失败，已拒绝自动安装。请前往官方 Release 页面核实。",
                        "Publisher Ed25519 signature verification failed. Silent installation was blocked; please verify on the official Release page."
                    ))
                    return

                case .unsigned:
                    inPlaceFallbackNotice = L10n.t(
                        "该版本未附带发布者 Ed25519 签名，已改用打开安装包手动替换。",
                        "This release has no Ed25519 publisher signature; falling back to opening the verified DMG."
                    )

                case .verified(let signedSHA):
                    guard signedSHA.lowercased() == sha256Hex.lowercased() else {
                        downloadState = .failed(L10n.t(
                            "签名清单中的 SHA-256 与安装包不一致，已拒绝自动安装。",
                            "Signed checksum does not match the downloaded installer; automatic installation blocked."
                        ))
                        return
                    }

                    downloadState = .stagingInstaller
                    let txID = UUID().uuidString
                    guard let baseDir = try? updateBaseDirectoryProvider() else {
                        inPlaceFallbackNotice = L10n.t("无法创建私有暂存目录，已改用打开安装包。", "Could not create private staging directory; falling back to opening DMG.")
                        break
                    }

                    let stageResult = await inPlaceStager(fileURL, rel.version, txID, baseDir)
                    guard !Task.isCancelled else { return }

                    switch stageResult {
                    case .failure(let err):
                        inPlaceFallbackNotice = L10n.t(
                            "静默解包未通过（\(err.localizedDescription)），已保留校验通过的安装包并改用打开安装包。",
                            "Silent staging did not pass (\(err.localizedDescription)); falling back to opening the verified DMG."
                        )

                    case .success(let staged):
                        activeStagedAppCleanupURL = staged.stagingRootURL
                        let procID = InPlaceUpdateCore.processIdentity(for: ProcessInfo.processInfo.processIdentifier)
                        let swapTempURL = targetAppURL.deletingLastPathComponent()
                            .appendingPathComponent(".WetShaveJournal.swap-\(txID).app", isDirectory: true)
                        let receiptURL = baseDir.appendingPathComponent("receipt-\(txID).json")
                        let outcomeURL = baseDir.appendingPathComponent("last_outcome.json")
                        let transaction = UpdateTransaction(
                            transactionID: txID,
                            expectedVersion: rel.version,
                            expectedBundleIdentifier: InPlaceUpdateCore.expectedBundleIdentifier,
                            oldPID: procID?.pid ?? ProcessInfo.processInfo.processIdentifier,
                            oldProcessStartMicros: procID?.startMicros ?? 0,
                            oldExecutablePath: procID?.executablePath ?? "",
                            targetAppPath: targetAppURL.standardizedFileURL.path,
                            stagedAppPath: staged.stagedAppURL.standardizedFileURL.path,
                            stagingRootPath: staged.stagingRootURL.standardizedFileURL.path,
                            swapTempAppPath: swapTempURL.standardizedFileURL.path,
                            verifiedDMGPath: fileURL.standardizedFileURL.path,
                            receiptPath: receiptURL.standardizedFileURL.path,
                            outcomePath: outcomeURL.standardizedFileURL.path,
                            createdAtISO: ISO8601DateFormatter().string(from: Date())
                        )

                        do {
                            let txURL = try InPlaceUpdateCore.writeTransaction(transaction, baseDirectory: baseDir)
                            quitForInstallation(
                                at: fileURL,
                                sha256Hex: sha256Hex,
                                canQuit: shouldQuitAfterOpening,
                                onReadyToTerminate: { [weak self] in
                                    guard let self else { return false }
                                    do {
                                        self.downloadState = .installingAndRelaunching
                                        try self.helperLauncher(helperURL, txURL)
                                        self.activeStagedAppCleanupURL = nil
                                        return true
                                    } catch {
                                        try? FileManager.default.removeItem(at: txURL)
                                        self.cleanupStagingFile()
                                        self.inPlaceFallbackNotice = L10n.t(
                                            "启动更新助手失败，已保留校验通过的安装包：\(error.localizedDescription)",
                                            "Failed to launch updater helper; verified DMG preserved: \(error.localizedDescription)"
                                        )
                                        return false
                                    }
                                }
                            )
                            return
                        } catch {
                            cleanupStagingFile()
                            inPlaceFallbackNotice = L10n.t(
                                "写入更新事务失败，已改用打开安装包。",
                                "Could not write update transaction; falling back to opening DMG."
                            )
                        }
                    }
                }
            } else {
                inPlaceFallbackNotice = L10n.t(
                    "未能获取签名校验清单，已改用打开安装包手动替换。",
                    "Could not fetch signed checksums manifest; falling back to opening the verified DMG."
                )
            }
        } else if shouldQuitAfterOpening != nil,
                  fileURL.pathExtension.lowercased() == "dmg",
                  case .ineligible(let reason) = inPlaceEligibilityProvider() {
            inPlaceFallbackNotice = reason
        }

        // 标准 DMG 降级路径（保留并打开已校验通过的安装包）
        downloadState = .openingInstaller
        let opening = Task { [installerOpener] in
            guard !Task.isCancelled else { return false }
            return await installerOpener(fileURL)
        }
        installerOpeningTask = opening
        let opened = await opening.value
        guard !opening.isCancelled else { return }
        installerOpeningTask = nil
        if opened, let shouldQuitAfterOpening {
            quitForInstallation(at: fileURL, sha256Hex: sha256Hex, canQuit: shouldQuitAfterOpening, onReadyToTerminate: nil)
        } else {
            downloadState = .completed(fileURL: fileURL, sha256Hex: sha256Hex, installerOpened: opened)
        }
    }

    private func quitForInstallation(
        at fileURL: URL,
        sha256Hex: String,
        canQuit: @escaping () -> Bool,
        onReadyToTerminate: (() -> Bool)?
    ) {
        let isInPlace = onReadyToTerminate != nil
        let waiting = UpdateDownloadState.waitingForBackgroundWork(
            fileURL: fileURL,
            sha256Hex: sha256Hex,
            installerOpened: !isInPlace
        )
        guard canQuit() else {
            downloadState = waiting
            return
        }

        if isInPlace {
            downloadState = .installingAndRelaunching
        } else {
            downloadState = .completed(fileURL: fileURL, sha256Hex: sha256Hex, installerOpened: true)
        }

        func performFinalQuitCheckAndTerminate(restoreRelease: GitHubReleaseInfo?) {
            guard canQuit() else {
                downloadState = waiting
                if let restoreRelease { availableRelease = restoreRelease }
                return
            }
            if let onReadyToTerminate {
                guard onReadyToTerminate() else {
                    downloadState = .completed(fileURL: fileURL, sha256Hex: sha256Hex, installerOpened: false)
                    if let restoreRelease { availableRelease = restoreRelease }
                    return
                }
            }
            applicationTerminator()
        }

        guard let release = availableRelease else {
            performFinalQuitCheckAndTerminate(restoreRelease: nil)
            return
        }

        // 结合具体宿主窗口的 NSWindow.didEndSheetNotification 与 1.2s 超时上限，彻底防止模态动画拦截退出
        clearSheetDismissWaiters()
        let sheetHostWindow = NSApplication.shared.windows.first { $0.attachedSheet != nil }

        quitAfterSheetDismissal = { [weak self] in
            guard self != nil else { return }
            performFinalQuitCheckAndTerminate(restoreRelease: release)
        }

        if let hostWindow = sheetHostWindow {
            awaitingAppKitSheetEnd = true
            sheetEndObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndSheetNotification,
                object: hostWindow,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.completePendingQuitIfReady()
                }
            }
            sheetDismissTimeoutTask = Task { [weak self] in
                guard let self else { return }
                try? await Task.sleep(nanoseconds: self.sheetDismissTimeoutNanoseconds)
                guard !Task.isCancelled, self.quitAfterSheetDismissal != nil else { return }
                if !NSApplication.shared.windows.contains(where: { $0.attachedSheet != nil })
                    && NSApplication.shared.modalWindow == nil {
                    self.completePendingQuitIfReady()
                } else {
                    self.clearSheetDismissWaiters()
                    self.quitAfterSheetDismissal = nil
                    self.cleanupStagingFile()
                    self.downloadState = .completed(fileURL: fileURL, sha256Hex: sha256Hex, installerOpened: !isInPlace)
                    self.inPlaceFallbackNotice = L10n.t(
                        "更新弹窗未能在 1.2 秒内关闭，已保留已校验安装包，请点击「稍后安装」后手动退出并安装。",
                        "The update sheet did not finish closing within 1.2s. The verified installer has been preserved—dismiss this sheet and quit manually to install."
                    )
                    self.availableRelease = release
                }
            }
        }
        availableRelease = nil
    }

    func openInstallerAndQuitIfReady(_ canQuit: @escaping () -> Bool) async {
        guard quitAfterSheetDismissal == nil, canQuit() else { return }
        switch downloadState {
        case let .waitingForBackgroundWork(fileURL, sha256Hex, installerOpened),
             let .completed(fileURL, sha256Hex, installerOpened):
            await resumeInstaller(at: fileURL, sha256Hex: sha256Hex, installerOpened: installerOpened, canQuit: canQuit)
        default:
            break
        }
    }

    private func resumeInstaller(
        at fileURL: URL,
        sha256Hex: String,
        installerOpened: Bool,
        canQuit: @escaping () -> Bool
    ) async {
        if installerOpened {
            quitForInstallation(at: fileURL, sha256Hex: sha256Hex, canQuit: canQuit, onReadyToTerminate: nil)
            return
        }
        guard (try? UpdateSecurityPolicy.sha256Hex(ofFileAt: fileURL)) == sha256Hex else {
            downloadState = .failed(L10n.t("安装包校验失败，请重新下载。", "The installer did not pass verification. Download it again."))
            return
        }
        await presentInstaller(at: fileURL, sha256Hex: sha256Hex, shouldQuitAfterOpening: canQuit)
    }

    /// 对下载落盘的临时文件执行安全验证、移动到目标目录并仅在全部校验通过后触发安装（可供测试直接驱动）
    @discardableResult
    func finalizeDownloadedTempFile(
        stagingURL: URL,
        release: GitHubReleaseInfo,
        asset: GitHubReleaseAsset,
        httpResponse: HTTPURLResponse?,
        shouldQuitAfterOpening: (() -> Bool)? = nil
    ) async -> Result<URL, UpdateVerificationError> {
        downloadState = .verifying

        let verification = UpdateSecurityPolicy.verifyDownloadedArtifact(
            tempFileURL: stagingURL,
            asset: asset,
            expectedVersion: release.version,
            httpResponse: httpResponse,
            repo: Self.githubRepo
        )

        switch verification {
        case .failure(let error):
            try? FileManager.default.removeItem(at: stagingURL)
            downloadState = .failed(error.localizedDescription)
            return .failure(error)

        case .success(let sha256Hex):
            let fm = FileManager.default
            let downloadsDir = downloadsDirectoryProvider()
            let safeName = (asset.name as NSString).lastPathComponent
            let destURL = downloadsDir.appendingPathComponent(safeName.isEmpty ? "WetShaveJournal-Update.dmg" : safeName)
            do {
                try fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.moveItem(at: stagingURL, to: destURL)
                await presentInstaller(at: destURL, sha256Hex: sha256Hex, release: release, shouldQuitAfterOpening: shouldQuitAfterOpening)
                return .success(destURL)
            } catch {
                try? fm.removeItem(at: stagingURL)
                let ioErr = UpdateVerificationError.ioFailed(error.localizedDescription)
                downloadState = .failed(ioErr.localizedDescription)
                return .failure(ioErr)
            }
        }
    }

    // MARK: - 静态兼容转发（供 UI 与测试调用）

    nonisolated static func normalizeVersion(_ raw: String) -> String {
        UpdateReleaseParser.normalizeVersion(raw)
    }

    nonisolated static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        UpdateReleaseParser.isNewerVersion(candidate, than: current)
    }

    nonisolated static func selectPreferredAsset(from assets: [GitHubReleaseAsset]) -> GitHubReleaseAsset? {
        UpdateReleaseParser.selectPreferredAsset(from: assets, repo: githubRepo)
    }

    nonisolated static func localizedReleaseNotes(from rawBody: String, isEnglish: Bool) -> String {
        UpdateReleaseParser.localizedReleaseNotes(from: rawBody, isEnglish: isEnglish)
    }

    nonisolated static func formatMB(_ bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }
}

// MARK: - URLSessionDownloadDelegate（安全重定向拦截 + 临时隔离落盘 + SHA-256 校验）

extension UpdateService: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let targetURL = request.url,
           UpdateSecurityPolicy.isAllowedDownloadRedirectURL(targetURL, repo: Self.githubRepo) {
            completionHandler(request)
        } else {
            let blockedHost = request.url?.host ?? request.url?.absoluteString ?? "unknown"
            Task { @MainActor in
                guard task === self.activeDownloadTask else { return }
                self.cancelDownload()
                self.downloadState = .failed(UpdateVerificationError.unauthorizedSourceURL(blockedHost).localizedDescription)
            }
            completionHandler(nil)
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        Task { @MainActor in
            guard downloadTask === self.activeDownloadTask else { return }
            let expected = self.activeDownloadAsset?.size ?? 0
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expected
            let progress = total > 0 ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(total))) : 0
            self.downloadState = .downloading(
                progress: progress,
                downloadedBytes: totalBytesWritten,
                totalBytes: total
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let fm = FileManager.default
        let stagingURL = fm.temporaryDirectory.appendingPathComponent("wsj-update-\(UUID().uuidString).tmp")
        let httpResponse = downloadTask.response as? HTTPURLResponse

        do {
            try fm.moveItem(at: location, to: stagingURL)
        } catch {
            let errMsg = error.localizedDescription
            Task { @MainActor in
                guard downloadTask === self.activeDownloadTask else { return }
                self.finishDownloadSession()
                self.downloadState = .failed(UpdateVerificationError.ioFailed(errMsg).localizedDescription)
            }
            return
        }

        Task { @MainActor in
            guard downloadTask === self.activeDownloadTask,
                  let release = self.activeDownloadRelease,
                  let asset = self.activeDownloadAsset else {
                try? FileManager.default.removeItem(at: stagingURL)
                return
            }
            self.activeStagingURL = stagingURL
            let shouldQuit = self.shouldQuitAfterOpening
            self.finishDownloadSession()
            _ = await self.finalizeDownloadedTempFile(
                stagingURL: stagingURL,
                release: release,
                asset: asset,
                httpResponse: httpResponse,
                shouldQuitAfterOpening: shouldQuit
            )
            if self.activeStagingURL == stagingURL {
                self.activeStagingURL = nil
            }
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error = error else { return }
        let nsError = error as NSError
        Task { @MainActor in
            guard task === self.activeDownloadTask else { return }
            self.finishDownloadSession()
            self.cleanupStagingFile()
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                if case .downloading = self.downloadState {
                    self.downloadState = .idle
                }
            } else {
                self.downloadState = .failed(error.localizedDescription)
            }
        }
    }

    private func finishDownloadSession() {
        activeDownloadTask = nil
        downloadSession?.finishTasksAndInvalidate()
        downloadSession = nil
        activeDownloadRelease = nil
        activeDownloadAsset = nil
        shouldQuitAfterOpening = nil
    }
}
