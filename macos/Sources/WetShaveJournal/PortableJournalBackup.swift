import Foundation
import CryptoKit
import Darwin

/// Portable folder: original journal bytes, optimized Photos assets (also those detached
/// but still stored), and custom logos. No credentials, camera originals or sync settings.
enum PortableJournalBackup {
    struct Receipt: Equatable, Sendable {
        let directory: URL
        let entries: Int
        let photos: Int
        let logos: Int
    }
    private struct Asset: Codable, Equatable { var path: String; var bytes: Int64; var sha256: String }
    private struct Manifest: Codable { var format: String; var version: Int; var assets: [Asset] }
    private static let marker = "org.wetshavejournal.portable-backup"
    private static let manifestName = "backup-manifest.json"
    private static let fm = FileManager.default

    private struct Failure: LocalizedError {
        let zh: String
        let en: String
        var errorDescription: String? { L10n.t(zh, en) }
    }
    private static func invalid(_ zh: String, _ en: String) -> Error { Failure(zh: zh, en: en) }
    private static func type(at url: URL) throws -> FileAttributeType? {
        do { return try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile { return nil }
    }
    private static func requireDirectory(_ url: URL) throws {
        guard try type(at: url) == .typeDirectory else {
            throw invalid("目录缺失或是符号链接：\(url.lastPathComponent)", "Missing folder or symbolic link: \(url.lastPathComponent)")
        }
    }
    private static func requireFile(_ url: URL) throws {
        guard try type(at: url) == .typeRegular else {
            throw invalid("文件缺失或不是普通文件：\(url.lastPathComponent)", "Missing or non-regular file: \(url.lastPathComponent)")
        }
    }
    private static func validHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func validPath(_ path: String) -> Bool {
        if path == "journal.json" { return true }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let name = String(parts[1])
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        switch parts[0] {
        case "Photos": return name.hasSuffix(".jpg") && validHash(String(name.dropLast(4)))
        case "CustomLogos":
            return BrandLogoCache.supportedImageExtensions.contains((name as NSString).pathExtension.lowercased())
        default: return false
        }
    }
    private static func contents(_ root: URL, _ folder: String) throws -> [String] {
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        guard try type(at: dir) != nil else { return [] }
        try requireDirectory(dir)
        let urls = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        var paths: [String] = []
        for u in urls {
            let path = folder + "/" + u.lastPathComponent
            guard validPath(path) else {
                let ext = u.pathExtension.lowercased()
                if (folder == "Photos" && ext == "jpg") ||
                    (folder == "CustomLogos" && BrandLogoCache.supportedImageExtensions.contains(ext)) {
                    throw invalid("素材文件名无效：\(u.lastPathComponent)", "Invalid asset filename: \(u.lastPathComponent)")
                }
                continue
            }
            try requireFile(u)
            paths.append(path)
        }
        return paths.sorted()
    }
    private static func validateNames(_ paths: [String]) throws {
        var seen: Set<String> = []
        for path in paths {
            let normalized = path.precomposedStringWithCanonicalMapping.lowercased()
            guard validPath(path), seen.insert(normalized).inserted else {
                throw invalid("清单存在不支持或重复的相对路径", "Unsupported or duplicate relative path in backup manifest.")
            }
        }
        guard seen.contains("journal.json") else { throw invalid("缺少 journal.json", "Missing journal.json.") }
    }
    private static func readJournal(_ bytes: Data) throws -> JournalDatabase {
        // The shared decoder validates required entries, versions, IDs and tombstones.
        let db = try JSONDecoder().decode(JournalDatabase.self, from: bytes)
        guard (1...JournalDatabase.currentSchemaVersion).contains(db.schemaVersion ?? 1) else {
            throw invalid("需要与此日记格式兼容的应用版本", "Unsupported journal format. Use a compatible app version.")
        }
        return db
    }
    private static func checkReferences(_ database: JournalDatabase, _ paths: [String]) throws {
        let available = Set(paths)
        for hash in database.photoAttachments?.activeHashes(entryIDs: Set(database.entries.map(\.id))) ?? [] {
            guard validHash(hash), available.contains("Photos/" + hash + ".jpg") else {
                throw invalid("缺少日记或器材引用的照片：\(hash)。请先完成照片同步。", "Referenced photo missing: \(hash). Finish photo sync first.")
            }
        }
    }

    /// The digest covers the exact chunks written, not a cached checksum. Do not follow
    /// symbolic links or overwrite any file, even when another process changes a filename.
    private static func transfer(_ url: URL, _ path: String, to dst: URL? = nil) throws -> Asset {
        try requireFile(url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw invalid("只支持普通文件：\(path)", "Only regular files are supported: \(path)")
        }
        var target: FileHandle?
        if let dst {
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            let out = open(dst.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard out >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            target = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        }
        defer { try? target?.close() }
        var hash = SHA256()
        var count: Int64 = 0
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try target?.write(contentsOf: chunk)
            hash.update(data: chunk)
            count += Int64(chunk.count)
        }
        try target?.synchronize()
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard count > 0, !path.hasPrefix("Photos/") || path == "Photos/\(digest).jpg" else {
            throw invalid("文件为空或照片哈希错误：\(path)", "Empty asset or photo hash mismatch: \(path)")
        }
        return Asset(path: path, bytes: count, sha256: digest)
    }
    private static func outside(_ dest: URL, _ protected: URL) throws {
        // Compare existing ancestors by file identity as well as path: case-only aliases
        // on a case-insensitive volume or an alias through /var vs /private/var must not
        // allow a restore into the live library.
        let source = protected.resolvingSymlinksInPath().standardizedFileURL
        let resolved = dest.resolvingSymlinksInPath().standardizedFileURL
        if resolved.path == source.path || resolved.path.hasPrefix(source.path.hasSuffix("/") ? source.path : source.path + "/") {
            throw invalid("请选择当前数据或备份目录之外的位置", "Choose a location outside the current data or backup folder.")
        }
        var boundary = stat()
        guard lstat(source.path, &boundary) == 0 else { return }
        var p = resolved.deletingLastPathComponent()
        while true {
            var node = stat()
            if lstat(p.path, &node) == 0, node.st_dev == boundary.st_dev, node.st_ino == boundary.st_ino {
                throw invalid("请选择当前数据或备份目录之外的位置", "Choose a location outside the current data or backup folder.")
            }
            let parent = p.deletingLastPathComponent()
            if parent.path == p.path || p.path == "/" || p.path.isEmpty { break }
            p = parent
        }
    }
    /// Stage beside the destination on the same volume. Exclusive rename publishes the
    /// complete tree atomically and cannot replace even an empty directory.
    private static func transaction<T>(_ destination: URL, _ body: (URL) throws -> T) throws -> T {
        let parent = destination.deletingLastPathComponent()
        try requireDirectory(parent)
        guard try type(at: destination) == nil else {
            throw invalid("目标已存在，请选择新目录；未覆盖任何内容", "Destination exists. Choose a new folder; nothing was overwritten.")
        }
        let stage = parent.appendingPathComponent(".wsj-stage-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let result = try body(stage)
        guard renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == ENOTSUP || code == EINVAL || code == EXDEV {
                throw invalid("目标磁盘不支持安全提交。请选择本机文件夹，验证完成后再复制到目标磁盘。",
                              "This volume cannot safely publish the folder. Choose a local folder, then copy the verified result.")
            }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return result
    }

    static func export(journal: Data, from source: URL, to destination: URL) throws -> Receipt {
        try outside(destination, source)
        try requireDirectory(source)
        let database = try readJournal(journal)
        let paths = try ["journal.json"] + contents(source, "Photos") + contents(source, "CustomLogos")
        try validateNames(paths)
        try checkReferences(database, paths)
        return try transaction(destination) { stage in
            var assets: [Asset] = []
            for path in paths {
                let dst = stage.appendingPathComponent(path)
                if path == "journal.json" {
                    try journal.write(to: dst, options: .withoutOverwriting)
                    assets.append(try transfer(dst, path))
                } else {
                    assets.append(try transfer(source.appendingPathComponent(path), path, to: dst))
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(Manifest(format: marker, version: 1, assets: assets))
                .write(to: stage.appendingPathComponent(manifestName), options: .withoutOverwriting)
            // Do not return "verified" until the actual files have been read back.
            let result = try checkedCopy(from: stage, to: nil)
            return Receipt(directory: destination, entries: result.entries, photos: result.photos, logos: result.logos)
        }
    }
    static func restore(from backup: URL, to newDirectory: URL, protecting currentData: URL) throws -> Receipt {
        try outside(newDirectory, backup)
        try outside(newDirectory, currentData)
        return try transaction(newDirectory) { stage in
            let result = try checkedCopy(from: backup, to: stage)
            return Receipt(directory: newDirectory, entries: result.entries, photos: result.photos, logos: result.logos)
        }
    }
    private static func checkedCopy(from backup: URL, to output: URL?) throws -> Receipt {
        try requireDirectory(backup)
        let mfURL = backup.appendingPathComponent(manifestName)
        try requireFile(mfURL)
        let size = (try fm.attributesOfItem(atPath: mfURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= 32 * 1024 * 1024 else { throw invalid("清单为空或过大", "Empty or oversized backup manifest.") }
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: mfURL))
        guard manifest.format == marker, manifest.version == 1 else {
            throw invalid("请选择包含受支持清单的完整备份文件夹", "Select a full backup folder containing a supported manifest.")
        }
        let paths = manifest.assets.map(\.path)
        try validateNames(paths)
        let actual = try ["journal.json"] + contents(backup, "Photos") + contents(backup, "CustomLogos")
        guard Set(actual) == Set(paths) else { throw invalid("素材文件与备份清单不符", "Asset files do not match the backup manifest.") }
        for asset in manifest.assets {
            guard validHash(asset.sha256), asset.bytes > 0 else { throw invalid("无效校验信息：\(asset.path)", "Invalid integrity record: \(asset.path)") }
            let copied = try transfer(backup.appendingPathComponent(asset.path), asset.path, to: output?.appendingPathComponent(asset.path))
            guard copied == asset else { throw invalid("文件校验失败：\(asset.path)", "File verification failed: \(asset.path)") }
        }
        let raw = try Data(contentsOf: (output ?? backup).appendingPathComponent("journal.json"))
        guard PhotoStorageService.digest(raw) == manifest.assets.first(where: { $0.path == "journal.json" })?.sha256 else {
            throw invalid("日记在验证期间已更改，请重试", "Journal changed during verification. Try again.")
        }
        let database = try readJournal(raw)
        try checkReferences(database, paths)
        return Receipt(directory: output ?? backup, entries: database.entries.count,
                       photos: paths.filter { $0.hasPrefix("Photos/") }.count,
                       logos: paths.filter { $0.hasPrefix("CustomLogos/") }.count)
    }
}
