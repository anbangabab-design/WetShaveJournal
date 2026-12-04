import Foundation
import AppKit
import Darwin

enum InPlaceUpdateEligibility: Equatable {
    case eligible(targetAppURL: URL, helperURL: URL)
    case ineligible(reason: String)
}

enum UpdateInstallerError: LocalizedError, Equatable {
    case unsupportedEnvironment(String)
    case dmgAttachFailed(String)
    case appBundleNotFoundInDMG
    case copyFailed(String)
    case bundleIdentifierMismatch(expected: String, actual: String)
    case versionMismatch(expected: String, actual: String)
    case executableMissing
    case codesignVerificationFailed(String)
    case transactionCreationFailed(String)
    case helperLaunchFailed(String)
    case swapFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .unsupportedEnvironment(let reason):
            return reason
        case .dmgAttachFailed(let detail):
            return L10n.t("无法静默挂载安装包：\(detail)", "Could not mount installer image: \(detail)")
        case .appBundleNotFoundInDMG:
            return L10n.t("安装包中未找到 WetShaveJournal.app", "WetShaveJournal.app was not found inside the installer image.")
        case .copyFailed(let detail):
            return L10n.t("复制新版应用失败：\(detail)", "Failed to stage new app bundle: \(detail)")
        case .bundleIdentifierMismatch(let expected, let actual):
            return L10n.t("安装包标识不匹配（期望 \(expected)，实际 \(actual)）", "Bundle identifier mismatch (expected \(expected), got \(actual)).")
        case .versionMismatch(let expected, let actual):
            return L10n.t("安装包版本不匹配（期望 v\(expected)，实际 v\(actual)）", "Bundle version mismatch (expected v\(expected), got v\(actual)).")
        case .executableMissing:
            return L10n.t("安装包缺少可执行文件", "Staged app bundle is missing its executable.")
        case .codesignVerificationFailed(let detail):
            return L10n.t("新版应用完整性校验失败：\(detail)", "Staged app integrity check failed: \(detail)")
        case .transactionCreationFailed(let detail):
            return L10n.t("创建更新事务失败：\(detail)", "Failed to create update transaction: \(detail)")
        case .helperLaunchFailed(let detail):
            return L10n.t("无法启动更新助手：\(detail)", "Failed to launch updater helper: \(detail)")
        case .swapFailed(let code):
            return L10n.t("原子交换应用目录失败（errno=\(code)）", "Atomic app swap failed (errno=\(code)).")
        }
    }
}

struct ProcessIdentitySnapshot: Equatable {
    let pid: Int32
    let startMicros: Int64
    let executablePath: String
}

struct StartupUpdateNotice: Equatable {
    let isError: Bool
    let message: String
    let fallbackDMGURL: URL?
}

/// 原地原子更新核心引擎（RENAME_SWAP、私有 0700 暂存、进程身份校验、启动健康回执与自动回滚）
enum InPlaceUpdateCore {
    nonisolated static let expectedBundleIdentifier = "com.personal.wetshavejournal"
    nonisolated static let helperRelativePath = "Contents/Helpers/WetShaveJournalUpdater"

    // MARK: - 1. 进程身份绑定（防 PID 复用误判）

    nonisolated static func processIdentity(for pid: Int32) -> ProcessIdentitySnapshot? {
        guard pid > 0 else { return nil }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let rc = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard rc == 0, size > 0 else { return nil }

        let startSec = Int64(info.kp_proc.p_starttime.tv_sec)
        let startUsec = Int64(info.kp_proc.p_starttime.tv_usec)
        let startMicros = startSec * 1_000_000 + startUsec

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let execPath = pathLen > 0 ? String(cString: pathBuffer) : ""
        return ProcessIdentitySnapshot(pid: pid, startMicros: startMicros, executablePath: execPath)
    }

    nonisolated static func isSameProcessAlive(
        pid: Int32,
        expectedStartMicros: Int64,
        expectedExecutablePath: String
    ) -> Bool {
        guard let current = processIdentity(for: pid) else { return false }
        guard current.startMicros == expectedStartMicros else { return false }
        if !expectedExecutablePath.isEmpty && !current.executablePath.isEmpty {
            return URL(fileURLWithPath: current.executablePath).standardizedFileURL.path
                == URL(fileURLWithPath: expectedExecutablePath).standardizedFileURL.path
        }
        return true
    }

    // MARK: - 2. 原地替换资格与卷能力探测（含 volumeSupportsSwapRenaming）

    nonisolated static func evaluateEligibility(
        bundleURL: URL = Bundle.main.bundleURL,
        fileManager: FileManager = .default,
        requiresBundledHelper: Bool = true
    ) -> InPlaceUpdateEligibility {
        let standardized = bundleURL.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app" else {
            return .ineligible(reason: L10n.t("当前非 .app 应用包环境，将改用打开安装包方式。", "Not running from an .app bundle; falling back to DMG installer."))
        }
        guard fileManager.fileExists(atPath: standardized.path) else {
            return .ineligible(reason: L10n.t("无法定位当前应用包路径。", "Current app bundle path does not exist."))
        }
        if standardized.path.hasPrefix("/Volumes/") {
            return .ineligible(reason: L10n.t("当前正从挂载卷运行，请先拖入「应用程序」文件夹后再自动更新。", "Running from a mounted volume; please move to Applications first."))
        }
        if standardized.path.contains("/AppTranslocation/") {
            return .ineligible(reason: L10n.t("当前处于系统隔离只读路径，将改用打开安装包方式。", "Running from a translocated read-only path; falling back to DMG installer."))
        }

        let parentDir = standardized.deletingLastPathComponent()
        guard let volumeValues = try? parentDir.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeIsReadOnlyKey]) else {
            return .ineligible(reason: L10n.t("无法检测目标磁盘的原子交换能力，将改用打开安装包方式。", "Could not verify volume swap-renaming support; falling back to DMG installer."))
        }
        if volumeValues.volumeIsReadOnly == true {
            return .ineligible(reason: L10n.t("当前应用所在磁盘为只读，将改用打开安装包方式。", "Target volume is read-only; falling back to DMG installer."))
        }
        guard volumeValues.volumeSupportsSwapRenaming == true else {
            return .ineligible(reason: L10n.t("当前磁盘不支持原子交换（RENAME_SWAP），将改用打开安装包方式。", "Target volume does not support atomic swap renaming; falling back to DMG installer."))
        }

        guard fileManager.isWritableFile(atPath: parentDir.path),
              fileManager.isWritableFile(atPath: standardized.path) else {
            return .ineligible(reason: L10n.t("当前用户对应用目录无写权限，将改用打开安装包方式。", "No write permission for target app location; falling back to DMG installer."))
        }

        let helperURL = standardized.appendingPathComponent(helperRelativePath)
        if requiresBundledHelper {
            guard fileManager.isExecutableFile(atPath: helperURL.path) else {
                return .ineligible(reason: L10n.t("当前版本缺少内置更新助手，将改用打开安装包方式。", "Bundled updater helper is unavailable; falling back to DMG installer."))
            }
        }
        return .eligible(targetAppURL: standardized, helperURL: helperURL)
    }

    // MARK: - 3. 私有 0700 暂存与事务目录

    nonisolated static func privateUpdateBaseDirectory(
        appSupportURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        let baseSupport: URL
        if let custom = appSupportURL {
            baseSupport = custom
        } else {
            baseSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        }
        let dir = baseSupport.appendingPathComponent("WetShaveJournal_Updates", isDirectory: true)
        try ensurePrivateDirectory(dir, fileManager: fileManager)
        return dir
    }

    nonisolated static func ensurePrivateDirectory(_ url: URL, fileManager: FileManager = .default) throws {
        if !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    // MARK: - 4. 静默挂载 DMG、私有暂存复制与仅卸载本次挂载卷

    nonisolated static func stageAppFromDMG(
        dmgURL: URL,
        expectedVersion: String,
        expectedBundleID: String = expectedBundleIdentifier,
        transactionID: String,
        baseDirectory: URL,
        runCodesignVerify: Bool = true
    ) async -> Result<(stagedAppURL: URL, stagingRootURL: URL), UpdateInstallerError> {
        let fm = FileManager.default
        let stagingRoot = baseDirectory
            .appendingPathComponent("staging", isDirectory: true)
            .appendingPathComponent(transactionID, isDirectory: true)
        do {
            try ensurePrivateDirectory(baseDirectory.appendingPathComponent("staging", isDirectory: true), fileManager: fm)
            try ensurePrivateDirectory(stagingRoot, fileManager: fm)
        } catch {
            return .failure(.copyFailed(error.localizedDescription))
        }

        let attach = await NotesSyncService.runProcess(
            executablePath: "/usr/bin/hdiutil",
            arguments: ["attach", "-readonly", "-nobrowse", "-noautoopen", "-plist", dmgURL.path],
            timeoutSeconds: 60
        )

        let mountPoints: [String]
        switch attach {
        case .failure(let err):
            try? fm.removeItem(at: stagingRoot)
            return .failure(.dmgAttachFailed(err.localizedDescription))
        case .success(let output):
            guard let plist = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil),
                  let dict = plist as? [String: Any],
                  let entities = dict["system-entities"] as? [[String: Any]] else {
                try? fm.removeItem(at: stagingRoot)
                return .failure(.dmgAttachFailed("invalid hdiutil plist"))
            }
            mountPoints = entities.compactMap { $0["mount-point"] as? String }
        }

        guard !mountPoints.isEmpty else {
            try? fm.removeItem(at: stagingRoot)
            return .failure(.dmgAttachFailed("no mount point returned"))
        }

        // 仅清理本次挂载创建的卷
        func detachCreatedMounts() async {
            for mp in mountPoints {
                let firstTry = await NotesSyncService.runProcess(
                    executablePath: "/usr/bin/hdiutil",
                    arguments: ["detach", mp],
                    timeoutSeconds: 15
                )
                if case .failure = firstTry {
                    _ = await NotesSyncService.runProcess(
                        executablePath: "/usr/bin/hdiutil",
                        arguments: ["detach", "-force", mp],
                        timeoutSeconds: 15
                    )
                }
            }
        }

        var sourceAppURL: URL? = nil
        for mp in mountPoints {
            let candidate = URL(fileURLWithPath: mp, isDirectory: true).appendingPathComponent("WetShaveJournal.app")
            if fm.fileExists(atPath: candidate.path) {
                sourceAppURL = candidate
                break
            }
        }

        guard let foundApp = sourceAppURL else {
            await detachCreatedMounts()
            try? fm.removeItem(at: stagingRoot)
            return .failure(.appBundleNotFoundInDMG)
        }

        let stagedAppURL = stagingRoot.appendingPathComponent("WetShaveJournal.app", isDirectory: true)
        let copyRes = await NotesSyncService.runProcess(
            executablePath: "/usr/bin/ditto",
            arguments: [foundApp.path, stagedAppURL.path],
            timeoutSeconds: 60
        )
        await detachCreatedMounts()

        if case .failure(let err) = copyRes {
            try? fm.removeItem(at: stagingRoot)
            return .failure(.copyFailed(err.localizedDescription))
        }

        let verify = await verifyStagedAppBundle(
            at: stagedAppURL,
            expectedVersion: expectedVersion,
            expectedBundleID: expectedBundleID,
            runCodesignVerify: runCodesignVerify
        )
        switch verify {
        case .success:
            return .success((stagedAppURL, stagingRoot))
        case .failure(let err):
            try? fm.removeItem(at: stagingRoot)
            return .failure(err)
        }
    }

    // MARK: - 5. 暂存包身份、版本与代码签名完整性核验

    nonisolated static func verifyStagedAppBundle(
        at appURL: URL,
        expectedVersion: String,
        expectedBundleID: String = expectedBundleIdentifier,
        runCodesignVerify: Bool = true
    ) async -> Result<Void, UpdateInstallerError> {
        let fm = FileManager.default
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plistObj = try? PropertyListSerialization.propertyList(from: plistData, format: nil),
              let info = plistObj as? [String: Any] else {
            return .failure(.executableMissing)
        }

        let actualBundleID = (info["CFBundleIdentifier"] as? String) ?? ""
        guard actualBundleID == expectedBundleID else {
            return .failure(.bundleIdentifierMismatch(expected: expectedBundleID, actual: actualBundleID))
        }

        let rawActualVersion = (info["WSJReleaseVersion"] as? String)
            ?? (info["CFBundleShortVersionString"] as? String)
            ?? ""
        let normalizedActual = UpdateReleaseParser.normalizeVersion(rawActualVersion)
        let normalizedExpected = UpdateReleaseParser.normalizeVersion(expectedVersion)
        guard !normalizedExpected.isEmpty, normalizedActual == normalizedExpected else {
            return .failure(.versionMismatch(expected: normalizedExpected, actual: normalizedActual))
        }

        let execName = (info["CFBundleExecutable"] as? String) ?? "WetShaveJournal"
        let execURL = appURL.appendingPathComponent("Contents/MacOS/\(execName)")
        guard fm.isExecutableFile(atPath: execURL.path) else {
            return .failure(.executableMissing)
        }

        if runCodesignVerify {
            let verifyRes = await NotesSyncService.runProcess(
                executablePath: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", appURL.path],
                timeoutSeconds: 30
            )
            if case .failure(let err) = verifyRes {
                return .failure(.codesignVerificationFailed(err.localizedDescription))
            }
        }
        return .success(())
    }

    // MARK: - 6. RENAME_SWAP 单系统调用原子交换与健康回执回滚核心

    nonisolated static func atomicSwapDirectories(first: URL, second: URL) throws {
        let rc = first.path.withCString { p1 in
            second.path.withCString { p2 in
                renamex_np(p1, p2, UInt32(RENAME_SWAP))
            }
        }
        guard rc == 0 else {
            throw UpdateInstallerError.swapFailed(errno)
        }
    }

    /// 核心事务执行器（供独立 Helper 与单元测试共享验证：RENAME_SWAP 交换 → 启动新版 → 等健康回执 → 成功清理旧版 / 失败原子换回旧版）
    nonisolated static func executeSwapTransaction(
        transaction: UpdateTransaction,
        fileManager: FileManager = .default,
        copyApp: (URL, URL) throws -> Void,
        verifyStagedApp: (URL) async -> Result<Void, UpdateInstallerError>,
        launchNewApp: (URL) -> Bool,
        waitForStartupReceipt: () async -> UpdateStartupReceipt?
    ) async -> UpdateTransactionOutcome {
        let targetURL = URL(fileURLWithPath: transaction.targetAppPath).standardizedFileURL
        let stagedURL = URL(fileURLWithPath: transaction.stagedAppPath).standardizedFileURL
        let swapTempURL = URL(fileURLWithPath: transaction.swapTempAppPath).standardizedFileURL
        let stagingRootURL = URL(fileURLWithPath: transaction.stagingRootPath).standardizedFileURL

        // 1. 交换前再次复核暂存包
        if case .failure(let err) = await verifyStagedApp(stagedURL) {
            try? fileManager.removeItem(at: stagingRootURL)
            return UpdateTransactionOutcome(
                transactionID: transaction.transactionID,
                status: "failed",
                message: err.localizedDescription,
                version: transaction.expectedVersion,
                dmgPath: transaction.verifiedDMGPath
            )
        }

        // 2. 复核目标卷支持 RENAME_SWAP
        let parentDir = targetURL.deletingLastPathComponent()
        guard let volValues = try? parentDir.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeIsReadOnlyKey]),
              volValues.volumeSupportsSwapRenaming == true,
              volValues.volumeIsReadOnly != true else {
            try? fileManager.removeItem(at: stagingRootURL)
            return UpdateTransactionOutcome(
                transactionID: transaction.transactionID,
                status: "failed",
                message: "Target volume does not support RENAME_SWAP.",
                version: transaction.expectedVersion,
                dmgPath: transaction.verifiedDMGPath
            )
        }

        // 3. 在目标同目录准备好完整待交换包
        if fileManager.fileExists(atPath: swapTempURL.path) {
            try? fileManager.removeItem(at: swapTempURL)
        }
        do {
            try copyApp(stagedURL, swapTempURL)
        } catch {
            try? fileManager.removeItem(at: swapTempURL)
            try? fileManager.removeItem(at: stagingRootURL)
            return UpdateTransactionOutcome(
                transactionID: transaction.transactionID,
                status: "failed",
                message: "Failed to prepare swap copy: \(error.localizedDescription)",
                version: transaction.expectedVersion,
                dmgPath: transaction.verifiedDMGPath
            )
        }

        // 4. RENAME_SWAP 单次原子交换（零空档：targetURL = 新版，swapTempURL = 完整旧版）
        do {
            try atomicSwapDirectories(first: swapTempURL, second: targetURL)
        } catch {
            try? fileManager.removeItem(at: swapTempURL)
            try? fileManager.removeItem(at: stagingRootURL)
            return UpdateTransactionOutcome(
                transactionID: transaction.transactionID,
                status: "failed",
                message: error.localizedDescription,
                version: transaction.expectedVersion,
                dmgPath: transaction.verifiedDMGPath
            )
        }

        // 5. 启动新版并等待其回报匹配版本、Bundle ID 与路径的健康回执
        let launched = launchNewApp(targetURL)
        let receipt = launched ? await waitForStartupReceipt() : nil
        let isReceiptHealthy: Bool = {
            guard let r = receipt else { return false }
            let expectedVer = UpdateReleaseParser.normalizeVersion(transaction.expectedVersion)
            let actualVer = UpdateReleaseParser.normalizeVersion(r.launchedVersion)
            let actualPath = URL(fileURLWithPath: r.launchedAppPath).standardizedFileURL.path
            return r.transactionID == transaction.transactionID
                && actualVer == expectedVer
                && r.launchedBundleIdentifier == transaction.expectedBundleIdentifier
                && actualPath == targetURL.path
        }()

        if isReceiptHealthy {
            // 新版已确认健康启动：清理旧版备份与暂存目录
            try? fileManager.removeItem(at: swapTempURL)
            try? fileManager.removeItem(at: stagingRootURL)
            return UpdateTransactionOutcome(
                transactionID: transaction.transactionID,
                status: "succeeded",
                message: L10n.t("已自动更新至 v\(transaction.expectedVersion)", "Updated to v\(transaction.expectedVersion)"),
                version: transaction.expectedVersion,
                dmgPath: nil
            )
        } else {
            // 启动失败或超时无回执：用 RENAME_SWAP 原子换回旧版，保留已校验的 DMG
            try? atomicSwapDirectories(first: swapTempURL, second: targetURL)
            try? fileManager.removeItem(at: swapTempURL)
            try? fileManager.removeItem(at: stagingRootURL)
            return UpdateTransactionOutcome(
                transactionID: transaction.transactionID,
                status: "rolled_back",
                message: L10n.t(
                    "新版 v\(transaction.expectedVersion) 启动未通过健康确认，已自动回滚至旧版并保留已校验安装包。",
                    "v\(transaction.expectedVersion) failed startup verification and was automatically rolled back. The verified DMG has been preserved."
                ),
                version: transaction.expectedVersion,
                dmgPath: transaction.verifiedDMGPath
            )
        }
    }

    // MARK: - 7. 事务写入、Helper 启动与新版冷启动健康回执

    nonisolated static func writeTransaction(
        _ transaction: UpdateTransaction,
        baseDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        let txDir = baseDirectory.appendingPathComponent("transactions", isDirectory: true)
        try ensurePrivateDirectory(txDir, fileManager: fileManager)
        let txURL = txDir.appendingPathComponent("\(transaction.transactionID).json")
        let data = try JSONEncoder().encode(transaction)
        try data.write(to: txURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: txURL.path)
        return txURL
    }

    nonisolated static func launchBundledHelper(helperURL: URL, transactionURL: URL) throws {
        // 先将 Helper 复制到私有目录运行，避免在 RENAME_SWAP 后旧包被清理时依赖原路径上的 helper 二进制
        let fm = FileManager.default
        let txDir = transactionURL.deletingLastPathComponent()
        let detachedHelperURL = txDir.appendingPathComponent("WetShaveJournalUpdater-\(UUID().uuidString)")
        try fm.copyItem(at: helperURL, to: detachedHelperURL)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: detachedHelperURL.path)

        let process = Process()
        process.executableURL = detachedHelperURL
        process.arguments = ["--transaction", transactionURL.path, "--cleanup-self"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// 新版（或回滚后的旧版）冷启动时调用：
    /// 1. 若存在匹配当前版本/BundleID/路径的待确认事务，写入启动回执让 Helper 确认成功并清理旧版备份；
    /// 2. 读取并消费一次性结果通知（更新成功提示 / 回滚提醒）。
    nonisolated static func handleStartupConfirmationAndOutcomes(
        currentVersion: String = AppMetadata.version,
        currentBundleURL: URL = Bundle.main.bundleURL,
        currentBundleID: String = Bundle.main.bundleIdentifier ?? expectedBundleIdentifier,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> StartupUpdateNotice? {
        guard let base = try? (baseDirectory ?? privateUpdateBaseDirectory(fileManager: fileManager)) else {
            return nil
        }
        let txDir = base.appendingPathComponent("transactions", isDirectory: true)
        let normalizedCurrentVersion = UpdateReleaseParser.normalizeVersion(currentVersion)
        let normalizedCurrentPath = currentBundleURL.standardizedFileURL.path

        var confirmedVersion: String? = nil
        if let files = try? fileManager.contentsOfDirectory(at: txDir, includingPropertiesForKeys: nil) {
            let decoder = JSONDecoder()
            let encoder = JSONEncoder()
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let tx = try? decoder.decode(UpdateTransaction.self, from: data) else {
                    continue
                }
                let expectedVer = UpdateReleaseParser.normalizeVersion(tx.expectedVersion)
                let expectedPath = URL(fileURLWithPath: tx.targetAppPath).standardizedFileURL.path
                if tx.expectedBundleIdentifier == currentBundleID,
                   expectedVer == normalizedCurrentVersion,
                   expectedPath == normalizedCurrentPath {
                    let receipt = UpdateStartupReceipt(
                        transactionID: tx.transactionID,
                        launchedVersion: normalizedCurrentVersion,
                        launchedBundleIdentifier: currentBundleID,
                        launchedAppPath: normalizedCurrentPath,
                        launchedPID: ProcessInfo.processInfo.processIdentifier,
                        confirmedAtISO: ISO8601DateFormatter().string(from: Date())
                    )
                    let receiptURL = URL(fileURLWithPath: tx.receiptPath)
                    if let rData = try? encoder.encode(receipt) {
                        try? rData.write(to: receiptURL, options: .atomic)
                        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receiptURL.path)
                        confirmedVersion = expectedVer
                    }
                }
            }
        }

        let outcomeURL = base.appendingPathComponent("last_outcome.json")
        if let data = try? Data(contentsOf: outcomeURL),
           let outcome = try? JSONDecoder().decode(UpdateTransactionOutcome.self, from: data) {
            try? fileManager.removeItem(at: outcomeURL)
            if outcome.status == "succeeded" {
                return StartupUpdateNotice(
                    isError: false,
                    message: L10n.t("已自动更新至 v\(outcome.version)", "Updated to v\(outcome.version)"),
                    fallbackDMGURL: nil
                )
            } else {
                let dmgURL = outcome.dmgPath.map { URL(fileURLWithPath: $0) }
                return StartupUpdateNotice(
                    isError: true,
                    message: outcome.message,
                    fallbackDMGURL: dmgURL
                )
            }
        }

        if let ver = confirmedVersion {
            return StartupUpdateNotice(
                isError: false,
                message: L10n.t("已自动更新至 v\(ver)", "Updated to v\(ver)"),
                fallbackDMGURL: nil
            )
        }
        return nil
    }
}
