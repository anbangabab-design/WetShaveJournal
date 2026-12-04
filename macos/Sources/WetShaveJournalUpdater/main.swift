import Foundation
import Darwin

struct UpdateTransaction: Codable {
    let transactionID: String
    let expectedVersion: String
    let expectedBundleIdentifier: String
    let oldPID: Int32
    let oldProcessStartMicros: Int64
    let oldExecutablePath: String
    let targetAppPath: String
    let stagedAppPath: String
    let stagingRootPath: String
    let swapTempAppPath: String
    let verifiedDMGPath: String
    let receiptPath: String
    let outcomePath: String
    let createdAtISO: String
}

struct UpdateStartupReceipt: Codable {
    let transactionID: String
    let launchedVersion: String
    let launchedBundleIdentifier: String
    let launchedAppPath: String
    let launchedPID: Int32
    let confirmedAtISO: String
}

struct UpdateTransactionOutcome: Codable {
    let transactionID: String
    let status: String
    let message: String
    let version: String
    let dmgPath: String?
}

func normalizeVersion(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.lowercased().hasPrefix("v") {
        s = String(s.dropFirst())
    }
    return s.trimmingCharacters(in: .whitespacesAndNewlines)
}

func processIdentity(for pid: Int32) -> (startMicros: Int64, execPath: String)? {
    guard pid > 0 else { return nil }
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    let rc = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
    guard rc == 0, size > 0 else { return nil }

    let startMicros = Int64(info.kp_proc.p_starttime.tv_sec) * 1_000_000 + Int64(info.kp_proc.p_starttime.tv_usec)
    var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let pathLen = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
    let execPath = pathLen > 0 ? String(cString: pathBuffer) : ""
    return (startMicros, execPath)
}

func isSameOldProcessAlive(_ tx: UpdateTransaction) -> Bool {
    guard let current = processIdentity(for: tx.oldPID) else { return false }
    guard current.startMicros == tx.oldProcessStartMicros else { return false }
    if !tx.oldExecutablePath.isEmpty && !current.execPath.isEmpty {
        return URL(fileURLWithPath: current.execPath).standardizedFileURL.path
            == URL(fileURLWithPath: tx.oldExecutablePath).standardizedFileURL.path
    }
    return true
}

func runSync(_ executable: String, arguments: [String]) -> Int32 {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    do {
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    } catch {
        return -1
    }
}

func verifyStagedApp(at appURL: URL, tx: UpdateTransaction) -> Bool {
    let fm = FileManager.default
    let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plistURL),
          let obj = try? PropertyListSerialization.propertyList(from: data, format: nil),
          let dict = obj as? [String: Any] else {
        return false
    }
    let bundleID = (dict["CFBundleIdentifier"] as? String) ?? ""
    guard bundleID == tx.expectedBundleIdentifier else { return false }
    let rawVer = (dict["WSJReleaseVersion"] as? String)
        ?? (dict["CFBundleShortVersionString"] as? String)
        ?? ""
    guard normalizeVersion(rawVer) == normalizeVersion(tx.expectedVersion) else { return false }
    let execName = (dict["CFBundleExecutable"] as? String) ?? "WetShaveJournal"
    let execURL = appURL.appendingPathComponent("Contents/MacOS/\(execName)")
    guard fm.isExecutableFile(atPath: execURL.path) else { return false }
    return runSync("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path]) == 0
}

func atomicSwap(_ first: URL, _ second: URL) -> Bool {
    let rc = first.path.withCString { p1 in
        second.path.withCString { p2 in
            renamex_np(p1, p2, UInt32(RENAME_SWAP))
        }
    }
    return rc == 0
}

func writeOutcome(_ outcome: UpdateTransactionOutcome, to path: String) {
    guard let data = try? JSONEncoder().encode(outcome) else { return }
    let url = URL(fileURLWithPath: path)
    try? data.write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

func runUpdater() -> Int32 {
    let args = CommandLine.arguments
    var txPath: String? = nil
    var cleanupSelf = false
    var i = 1
    while i < args.count {
        if args[i] == "--transaction", i + 1 < args.count {
            txPath = args[i + 1]
            i += 2
        } else if args[i] == "--cleanup-self" {
            cleanupSelf = true
            i += 1
        } else {
            i += 1
        }
    }

    let fm = FileManager.default
    defer {
        if cleanupSelf, let selfPath = args.first {
            try? fm.removeItem(atPath: selfPath)
        }
    }

    guard let txPath,
          let txData = try? Data(contentsOf: URL(fileURLWithPath: txPath)),
          let tx = try? JSONDecoder().decode(UpdateTransaction.self, from: txData) else {
        return 2
    }

    let txFileURL = URL(fileURLWithPath: txPath)
    let targetURL = URL(fileURLWithPath: tx.targetAppPath).standardizedFileURL
    let stagedURL = URL(fileURLWithPath: tx.stagedAppPath).standardizedFileURL
    let stagingRootURL = URL(fileURLWithPath: tx.stagingRootPath).standardizedFileURL
    let swapTempURL = URL(fileURLWithPath: tx.swapTempAppPath).standardizedFileURL
    let receiptURL = URL(fileURLWithPath: tx.receiptPath)

    // 1. 等待绑定的旧进程彻底退出（最多 15 秒；超时则不修改旧版并保留已校验 DMG）
    let exitDeadline = Date().addingTimeInterval(15.0)
    while isSameOldProcessAlive(tx) {
        if Date() >= exitDeadline {
            writeOutcome(
                UpdateTransactionOutcome(
                    transactionID: tx.transactionID,
                    status: "timed_out",
                    message: "旧版未在规定时间内退出，已保留旧版与已校验安装包。",
                    version: tx.expectedVersion,
                    dmgPath: tx.verifiedDMGPath
                ),
                to: tx.outcomePath
            )
            try? fm.removeItem(at: stagingRootURL)
            try? fm.removeItem(at: txFileURL)
            return 3
        }
        usleep(100_000)
    }

    // 2. 交换前再次复核暂存包完整性与卷 RENAME_SWAP 支持
    let parentDir = targetURL.deletingLastPathComponent()
    let volValues = try? parentDir.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey, .volumeIsReadOnlyKey])
    guard volValues?.volumeSupportsSwapRenaming == true,
          volValues?.volumeIsReadOnly != true,
          verifyStagedApp(at: stagedURL, tx: tx) else {
        writeOutcome(
            UpdateTransactionOutcome(
                transactionID: tx.transactionID,
                status: "failed",
                message: "交换前校验未通过，已保留旧版与已校验安装包。",
                version: tx.expectedVersion,
                dmgPath: tx.verifiedDMGPath
            ),
            to: tx.outcomePath
        )
        try? fm.removeItem(at: stagingRootURL)
        try? fm.removeItem(at: txFileURL)
        _ = runSync("/usr/bin/open", arguments: ["-n", targetURL.path])
        return 4
    }

    // 3. 在目标同目录用 ditto 准备完整待交换应用包
    if fm.fileExists(atPath: swapTempURL.path) {
        try? fm.removeItem(at: swapTempURL)
    }
    guard runSync("/usr/bin/ditto", arguments: [stagedURL.path, swapTempURL.path]) == 0 else {
        try? fm.removeItem(at: swapTempURL)
        try? fm.removeItem(at: stagingRootURL)
        try? fm.removeItem(at: txFileURL)
        writeOutcome(
            UpdateTransactionOutcome(
                transactionID: tx.transactionID,
                status: "failed",
                message: "准备新版替换目录失败，已保留旧版与已校验安装包。",
                version: tx.expectedVersion,
                dmgPath: tx.verifiedDMGPath
            ),
            to: tx.outcomePath
        )
        _ = runSync("/usr/bin/open", arguments: ["-n", targetURL.path])
        return 5
    }

    // 4. RENAME_SWAP 一次原子交换（零空档：targetURL = 新版，swapTempURL = 旧版完整备份）
    try? fm.removeItem(at: receiptURL)
    guard atomicSwap(swapTempURL, targetURL) else {
        try? fm.removeItem(at: swapTempURL)
        try? fm.removeItem(at: stagingRootURL)
        try? fm.removeItem(at: txFileURL)
        writeOutcome(
            UpdateTransactionOutcome(
                transactionID: tx.transactionID,
                status: "failed",
                message: "原子交换失败，已保留旧版与已校验安装包。",
                version: tx.expectedVersion,
                dmgPath: tx.verifiedDMGPath
            ),
            to: tx.outcomePath
        )
        _ = runSync("/usr/bin/open", arguments: ["-n", targetURL.path])
        return 6
    }

    // 5. 启动新版并等待其回写匹配事务、版本、Bundle ID 与路径的健康回执（最多 15 秒）
    let launchRC = runSync("/usr/bin/open", arguments: ["-n", targetURL.path])
    var confirmed = false
    if launchRC == 0 {
        let receiptDeadline = Date().addingTimeInterval(15.0)
        while Date() < receiptDeadline {
            if let rData = try? Data(contentsOf: receiptURL),
               let receipt = try? JSONDecoder().decode(UpdateStartupReceipt.self, from: rData) {
                let actualPath = URL(fileURLWithPath: receipt.launchedAppPath).standardizedFileURL.path
                if receipt.transactionID == tx.transactionID,
                   normalizeVersion(receipt.launchedVersion) == normalizeVersion(tx.expectedVersion),
                   receipt.launchedBundleIdentifier == tx.expectedBundleIdentifier,
                   actualPath == targetURL.path {
                    confirmed = true
                    break
                }
            }
            usleep(150_000)
        }
    }

    if confirmed {
        // 新版健康确认通过：清理旧版备份与全部临时文件
        try? fm.removeItem(at: swapTempURL)
        try? fm.removeItem(at: stagingRootURL)
        try? fm.removeItem(at: receiptURL)
        try? fm.removeItem(at: txFileURL)
        writeOutcome(
            UpdateTransactionOutcome(
                transactionID: tx.transactionID,
                status: "succeeded",
                message: "已自动更新至 v\(tx.expectedVersion)",
                version: tx.expectedVersion,
                dmgPath: nil
            ),
            to: tx.outcomePath
        )
        return 0
    } else {
        // 新版启动失败或未回报健康回执：使用 RENAME_SWAP 原子换回旧版，保留已校验 DMG，并拉起旧版
        _ = atomicSwap(swapTempURL, targetURL)
        try? fm.removeItem(at: swapTempURL)
        try? fm.removeItem(at: stagingRootURL)
        try? fm.removeItem(at: receiptURL)
        try? fm.removeItem(at: txFileURL)
        writeOutcome(
            UpdateTransactionOutcome(
                transactionID: tx.transactionID,
                status: "rolled_back",
                message: "新版 v\(tx.expectedVersion) 启动未通过健康确认，已自动回滚至旧版并保留已校验安装包。",
                version: tx.expectedVersion,
                dmgPath: tx.verifiedDMGPath
            ),
            to: tx.outcomePath
        )
        _ = runSync("/usr/bin/open", arguments: ["-n", targetURL.path])
        return 7
    }
}

exit(runUpdater())
