import XCTest
import CryptoKit
@testable import WetShaveJournal

final class MockUpdateTransport: UpdateNetworkTransport, @unchecked Sendable {
    private let handler: (URLRequest) async throws -> (Data, URLResponse)

    init(handler: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await handler(request)
    }
}

@MainActor
final class UpdateAndStatisticsTests: XCTestCase {

    // MARK: - S02 & R06: 在线更新安全校验与降级通道

    func testQuitForUpdateRequiresVerifiedFileAndSuccessfulOpen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wsj_quit_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = directory.appendingPathComponent("Downloads", isDirectory: true)
        let payload = Data("verified installer".utf8)
        let sha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let name = "WetShaveJournal-1.4.6-arm64.dmg"
        let releasePage = try XCTUnwrap(URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.4.6"))
        let download = try XCTUnwrap(URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.4.6/\(name)"))
        let asset = GitHubReleaseAsset(name: name, browserDownloadURL: download.absoluteString, size: Int64(payload.count), digest: "sha256:\(sha)")
        let release = GitHubReleaseInfo(tagName: "v1.4.6", version: "1.4.6", title: "v1.4.6", body: "", htmlURL: releasePage, matchedAsset: asset, downloadURL: download)

        var events: [String] = []
        var canOpenInstaller = true
        var backgroundWorkStartsOnOpen = false
        var backgroundWorkInProgress = false
        let service = UpdateService(
            installerOpener: {
                XCTAssertTrue(FileManager.default.fileExists(atPath: $0.path))
                events.append("open")
                if backgroundWorkStartsOnOpen {
                    backgroundWorkInProgress = true
                }
                return canOpenInstaller
            },
            applicationTerminator: { events.append("quit") },
            downloadsDirectoryProvider: { downloads },
            persistPreferences: false
        )
        func finalize(_ data: Data, canQuit: Bool) async throws -> Result<URL, UpdateVerificationError> {
            let staging = directory.appendingPathComponent(UUID().uuidString)
            try data.write(to: staging)
            return await service.finalizeDownloadedTempFile(
                stagingURL: staging, release: release, asset: asset, httpResponse: nil,
                shouldQuitAfterOpening: { canQuit && !backgroundWorkInProgress }
            )
        }

        let corrupted = Data(repeating: 0, count: payload.count)
        guard case .failure(.digestMismatch) = try await finalize(corrupted, canQuit: true) else {
            return XCTFail("Expected checksum failure")
        }
        XCTAssertEqual(events, [])

        _ = try await finalize(payload, canQuit: true).get()
        XCTAssertEqual(events, ["open", "quit"])

        events.removeAll()
        canOpenInstaller = false
        let savedInstaller = try await finalize(payload, canQuit: true).get()
        XCTAssertEqual(events, ["open"])
        XCTAssertEqual(service.downloadState, .completed(fileURL: savedInstaller, sha256Hex: sha, installerOpened: false))
        XCTAssertEqual(try Data(contentsOf: savedInstaller), payload)

        try corrupted.write(to: savedInstaller)
        canOpenInstaller = true
        await service.openInstallerAndQuitIfReady { true }
        XCTAssertEqual(events, ["open"])
        guard case .failed = service.downloadState else { return XCTFail("Expected retry to reject changed installer") }

        events.removeAll()
        canOpenInstaller = false
        _ = try await finalize(payload, canQuit: true).get()
        canOpenInstaller = true
        await service.openInstallerAndQuitIfReady { true }
        XCTAssertEqual(events, ["open", "open", "quit"])

        events.removeAll()
        let waitingInstaller = try await finalize(payload, canQuit: false).get()
        XCTAssertEqual(service.downloadState, .waitingForBackgroundWork(fileURL: waitingInstaller, sha256Hex: sha, installerOpened: false))
        await service.openInstallerAndQuitIfReady { false }
        XCTAssertEqual(events, [])
        await service.openInstallerAndQuitIfReady { true }
        XCTAssertEqual(events, ["open", "quit"])

        events.removeAll()
        _ = try await finalize(payload, canQuit: false).get()
        service.cancelDownload()
        await service.openInstallerAndQuitIfReady { true }
        XCTAssertEqual(service.downloadState, .idle)
        XCTAssertEqual(events, [])

        backgroundWorkStartsOnOpen = true
        let openedInstaller = try await finalize(payload, canQuit: true).get()
        XCTAssertEqual(service.downloadState, .waitingForBackgroundWork(fileURL: openedInstaller, sha256Hex: sha, installerOpened: true))
        XCTAssertEqual(events, ["open"])
        backgroundWorkInProgress = false
        await service.openInstallerAndQuitIfReady { !backgroundWorkInProgress }
        XCTAssertEqual(events, ["open", "quit"])

        events.removeAll()
        backgroundWorkStartsOnOpen = false
        service.availableRelease = release
        let installerWithSheet = try await finalize(payload, canQuit: true).get()
        XCTAssertNil(service.availableRelease)
        XCTAssertEqual(events, ["open"])

        backgroundWorkInProgress = true
        service.updateSheetDidDismiss()
        XCTAssertEqual(service.availableRelease, release)
        XCTAssertEqual(service.downloadState, .waitingForBackgroundWork(fileURL: installerWithSheet, sha256Hex: sha, installerOpened: true))
        XCTAssertEqual(events, ["open"])

        backgroundWorkInProgress = false
        await service.openInstallerAndQuitIfReady { !backgroundWorkInProgress }
        XCTAssertNil(service.availableRelease)
        XCTAssertEqual(events, ["open"])
        service.updateSheetDidDismiss()
        XCTAssertEqual(events, ["open", "quit"])

        let openingStarted = expectation(description: "Installer is mounting")
        var finishOpening: CheckedContinuation<Bool, Never>?
        let pendingOpen = UpdateService(
            installerOpener: { _ in
                await withCheckedContinuation { continuation in
                    finishOpening = continuation
                    openingStarted.fulfill()
                }
            },
            applicationTerminator: { XCTFail("Cancelling the installer window must leave the app running") },
            downloadsDirectoryProvider: { downloads },
            persistPreferences: false
        )
        let staging = directory.appendingPathComponent("pending.tmp")
        try payload.write(to: staging)
        let finalizing = Task {
            await pendingOpen.finalizeDownloadedTempFile(
                stagingURL: staging, release: release, asset: asset, httpResponse: nil,
                shouldQuitAfterOpening: { true }
            )
        }
        await fulfillment(of: [openingStarted], timeout: 2)
        XCTAssertEqual(pendingOpen.downloadState, .openingInstaller)
        pendingOpen.cancelDownload()
        finishOpening?.resume(returning: true)
        _ = try await finalizing.value.get()
        XCTAssertEqual(pendingOpen.downloadState, .idle)
    }

    func testCancellingDownloadPreparationDoesNotOpenOrQuit() async throws {
        let releasePage = try XCTUnwrap(URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.4.6"))
        let release = GitHubReleaseInfo(tagName: "v1.4.6", version: "1.4.6", title: "v1.4.6", body: "", htmlURL: releasePage, matchedAsset: nil, downloadURL: nil)
        let service = UpdateService(
            transport: MockUpdateTransport { _ in throw URLError(.notConnectedToInternet) },
            installerOpener: { _ in
                XCTFail("A cancelled update cannot open the installer")
                return false
            },
            applicationTerminator: { XCTFail("A cancelled update cannot quit the app") },
            persistPreferences: false
        )
        let task = try XCTUnwrap(service.startDownload(for: release) { true })
        XCTAssertEqual(service.downloadState, .preparing)
        XCTAssertNil(service.startDownload(for: release) { true })
        service.cancelDownload()
        await task.value
        XCTAssertEqual(service.downloadState, .idle)
    }

    func testSemVerComparisonAndPrereleaseRejection() {
        XCTAssertTrue(UpdateReleaseParser.isNewerVersion("1.3.10", than: "1.3.2"))
        XCTAssertTrue(UpdateReleaseParser.isNewerVersion("v1.4.0", than: "1.3.4"))
        XCTAssertTrue(UpdateReleaseParser.isNewerVersion("v1.4.6.1", than: "1.4.6"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("v1.4.6.1", than: "1.4.6.1"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("v1.4.6", than: "1.4.6.1"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("1.3.4", than: "1.3.4"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("1.3.3", than: "1.3.4"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("1.4.0-beta.1", than: "1.3.4"))
        XCTAssertFalse(UpdateReleaseParser.isNewerVersion("1.4.0-rc1", than: "1.3.4"))
        XCTAssertTrue(UpdateSecurityPolicy.isAllowedAssetFileName("WetShaveJournal-1.4.6.1-arm64.dmg", expectedVersion: "1.4.6.1"))
        XCTAssertFalse(UpdateSecurityPolicy.isAllowedAssetFileName("WetShaveJournal-1.4.6-arm64.dmg", expectedVersion: "1.4.6.1"))
    }

    func testReleaseDecodingAssetSelectionAndSourceAllowlist() throws {
        let validDigest = "sha256:" + String(repeating: "a", count: 64)
        let apiJSON = """
        {
          "tag_name": "v1.3.5",
          "name": "v1.3.5",
          "body": "## 简体中文\\n修复稳定性问题\\n\\n## English\\nStability fixes",
          "html_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.3.5",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "WetShaveJournal-1.3.5-source.zip",
              "browser_download_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.3.5/WetShaveJournal-1.3.5-source.zip",
              "size": 1000,
              "digest": "\(validDigest)"
            },
            {
              "name": "WetShaveJournal-1.3.5-x86_64.pkg",
              "browser_download_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.3.5/WetShaveJournal-1.3.5-x86_64.pkg",
              "size": 2000,
              "digest": "\(validDigest)"
            },
            {
              "name": "evil.pkg",
              "browser_download_url": "https://evil.example.com/WetShaveJournal-1.3.5-arm64.pkg",
              "size": 2000,
              "digest": "\(validDigest)"
            },
            {
              "name": "WetShaveJournal-1.3.5-arm64.pkg",
              "browser_download_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.3.5/WetShaveJournal-1.3.5-arm64.pkg",
              "size": 4096,
              "digest": "\(validDigest)"
            }
          ]
        }
        """

        let info = try UpdateReleaseParser.decodeAPIRelease(Data(apiJSON.utf8))
        XCTAssertEqual(info.version, "1.3.5")
        XCTAssertEqual(info.matchedAsset?.name, "WetShaveJournal-1.3.5-arm64.pkg")
        XCTAssertEqual(info.matchedAsset?.expectedSHA256Hex, String(repeating: "a", count: 64))

        // 双语日志自动截取
        XCTAssertEqual(UpdateReleaseParser.localizedReleaseNotes(from: info.body, isEnglish: false), "修复稳定性问题")
        XCTAssertEqual(UpdateReleaseParser.localizedReleaseNotes(from: info.body, isEnglish: true), "Stability fixes")

        // 预发布与草稿拒绝
        let preJSON = apiJSON.replacingOccurrences(of: "\"prerelease\": false", with: "\"prerelease\": true")
        XCTAssertThrowsError(try UpdateReleaseParser.decodeAPIRelease(Data(preJSON.utf8)))

        // 重定向主机白名单校验
        XCTAssertTrue(UpdateSecurityPolicy.isAllowedDownloadRedirectURL(URL(string: "https://objects.githubusercontent.com/file.pkg")!))
        XCTAssertTrue(UpdateSecurityPolicy.isAllowedDownloadRedirectURL(URL(string: "https://release-assets.githubusercontent.com/file.pkg")!))
        XCTAssertFalse(UpdateSecurityPolicy.isAllowedDownloadRedirectURL(URL(string: "https://attacker.com/file.pkg")!))
        XCTAssertFalse(UpdateSecurityPolicy.isAllowedDownloadRedirectURL(URL(string: "http://objects.githubusercontent.com/file.pkg")!))
    }

    func testS02ArtifactVerificationBlocksMismatchWrongSizeMissingDigestAndAllowsValid() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("wsj_upd_\(UUID().uuidString)", isDirectory: true)
        let downloadsDir = tempDir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data("fake-pkg-binary-content-v1.3.5".utf8)
        let realSHA = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let downloadURL = URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.3.5/WetShaveJournal-1.3.5.pkg")!
        let htmlURL = URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.3.5")!
        let okResp = HTTPURLResponse(url: URL(string: "https://objects.githubusercontent.com/release-1.3.5.pkg")!, statusCode: 200, httpVersion: nil, headerFields: nil)!

        var openedURLs: [URL] = []
        let service = UpdateService(
            transport: MockUpdateTransport { _ in throw URLError(.notConnectedToInternet) },
            currentVersionProvider: { "1.3.4" },
            installerOpener: {
                openedURLs.append($0)
                return true
            },
            downloadsDirectoryProvider: { downloadsDir },
            persistPreferences: false
        )

        func makeStaging() throws -> URL {
            let url = tempDir.appendingPathComponent("stage-\(UUID().uuidString).tmp")
            try payload.write(to: url)
            return url
        }

        // 1. 摘要不匹配 -> 删除临时文件且不打开
        let badDigestAsset = GitHubReleaseAsset(name: "WetShaveJournal-1.3.5.pkg", browserDownloadURL: downloadURL.absoluteString, size: Int64(payload.count), digest: "sha256:" + String(repeating: "0", count: 64))
        let releaseBadDigest = GitHubReleaseInfo(tagName: "v1.3.5", version: "1.3.5", title: "v1.3.5", body: "", htmlURL: htmlURL, matchedAsset: badDigestAsset, downloadURL: downloadURL)
        let stage1 = try makeStaging()
        let res1 = await service.finalizeDownloadedTempFile(stagingURL: stage1, release: releaseBadDigest, asset: badDigestAsset, httpResponse: okResp)
        if case .failure(.digestMismatch) = res1 {} else { XCTFail("Expected digestMismatch") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage1.path))
        XCTAssertTrue(openedURLs.isEmpty)

        // 2. 文件大小不匹配 -> 删除临时文件且不打开
        let wrongSizeAsset = GitHubReleaseAsset(name: "WetShaveJournal-1.3.5.pkg", browserDownloadURL: downloadURL.absoluteString, size: 99999, digest: "sha256:\(realSHA)")
        let stage2 = try makeStaging()
        let res2 = await service.finalizeDownloadedTempFile(stagingURL: stage2, release: releaseBadDigest, asset: wrongSizeAsset, httpResponse: okResp)
        if case .failure(.sizeMismatch) = res2 {} else { XCTFail("Expected sizeMismatch") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage2.path))
        XCTAssertTrue(openedURLs.isEmpty)

        // 3. 缺少摘要（网页降级无摘要）-> 删除临时文件且绝不打开
        let noDigestAsset = GitHubReleaseAsset(name: "WetShaveJournal-1.3.5.pkg", browserDownloadURL: downloadURL.absoluteString, size: Int64(payload.count), digest: nil)
        let stage3 = try makeStaging()
        let res3 = await service.finalizeDownloadedTempFile(stagingURL: stage3, release: releaseBadDigest, asset: noDigestAsset, httpResponse: okResp)
        if case .failure(.missingDigest) = res3 {} else { XCTFail("Expected missingDigest") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage3.path))
        XCTAssertTrue(openedURLs.isEmpty)

        // 4. 正确摘要与大小 -> 移动至下载目录并触发 opener（Mock，不实际启动安装程序）
        let goodAsset = GitHubReleaseAsset(name: "WetShaveJournal-1.3.5.pkg", browserDownloadURL: downloadURL.absoluteString, size: Int64(payload.count), digest: "sha256:\(realSHA)")
        let stage4 = try makeStaging()
        let res4 = await service.finalizeDownloadedTempFile(stagingURL: stage4, release: releaseBadDigest, asset: goodAsset, httpResponse: okResp)
        switch res4 {
        case .success(let dest):
            XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
            XCTAssertEqual(openedURLs, [dest])
        case .failure(let err):
            XCTFail("Expected verification success, got \(err)")
        }
    }

    func testWebFallbackBlocksAutoDownloadWhenAPIDigestRecoveryFails() async {
        let transport = MockUpdateTransport { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("api.github.com") {
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr.contains("/releases/latest") {
                let finalURL = URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.3.9")!
                let html = #"<div class="markdown-body"><h2>简体中文</h2><p>网页降级日志</p></div>"#
                return (Data(html.utf8), HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr.contains("/releases/expanded_assets/") {
                let assetsHTML = #"<a href="/anbangabab-design/WetShaveJournal/releases/download/v1.3.9/WetShaveJournal-1.3.9.pkg">pkg</a>"#
                return (Data(assetsHTML.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        let service = UpdateService(
            transport: transport,
            currentVersionProvider: { "1.3.4" },
            installerOpener: { _ in
                XCTFail("Must never auto-open unverified installer")
                return false
            },
            persistPreferences: false
        )

        await service.checkForUpdates(manual: true)
        guard let release = service.availableRelease else {
            return XCTFail("Expected web fallback to discover v1.3.9")
        }
        XCTAssertEqual(release.version, "1.3.9")
        XCTAssertTrue(release.isFromWebFallback)
        XCTAssertFalse(release.hasTrustedDigest)

        await service.startDownload(for: release) { false }?.value
        if case .failed(let msg) = service.downloadState {
            XCTAssertTrue(msg.contains("SHA-256"))
        } else {
            XCTFail("Expected missingDigest failure when API digest recovery fails, got \(service.downloadState)")
        }
    }

    func testSHA256SumsParsingFormatsAndConflictRejection() {
        let pkgSHA = String(repeating: "a", count: 64)
        let exeSHA = String(repeating: "b", count: 64)
        let upperSHA = String(repeating: "C", count: 64)

        let manifest = """
        # Generated by sha256sum artifacts/*
        \(pkgSHA)  artifacts/WetShaveJournal-1.4.1-arm64.pkg
        \(exeSHA) *artifacts/WetShaveJournal_1.4.1_x64-setup.exe
        SHA256 (./artifacts/WetShaveJournal_1.4.1_x64_en-US.msi) = \(upperSHA)
        """

        XCTAssertEqual(
            UpdateSecurityPolicy.parseSHA256Sums(manifest, matchingFileName: "WetShaveJournal-1.4.1-arm64.pkg"),
            pkgSHA
        )
        XCTAssertEqual(
            UpdateSecurityPolicy.parseSHA256Sums(manifest, matchingFileName: "WetShaveJournal_1.4.1_x64-setup.exe"),
            exeSHA
        )
        XCTAssertEqual(
            UpdateSecurityPolicy.parseSHA256Sums(manifest, matchingFileName: "WetShaveJournal_1.4.1_x64_en-US.msi"),
            upperSHA.lowercased()
        )
        XCTAssertNil(
            UpdateSecurityPolicy.parseSHA256Sums(manifest, matchingFileName: "NonExistent.pkg")
        )

        // 同文件名出现冲突摘要必须拒绝
        let conflicted = """
        \(pkgSHA)  artifacts/WetShaveJournal-1.4.1-arm64.pkg
        \(exeSHA)  WetShaveJournal-1.4.1-arm64.pkg
        """
        XCTAssertNil(
            UpdateSecurityPolicy.parseSHA256Sums(conflicted, matchingFileName: "WetShaveJournal-1.4.1-arm64.pkg")
        )
    }

    func testWebFallbackResolvesSHA256FromReleaseChecksumsAndAllowsVerifiedAutoOpen() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("wsj_upd_sums_\(UUID().uuidString)", isDirectory: true)
        let downloadsDir = tempDir.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data("verified-web-fallback-pkg-v1.4.1".utf8)
        let realSHA = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let otherSHA = String(repeating: "9", count: 64)
        let sumsText = """
        \(otherSHA)  artifacts/WetShaveJournal_1.4.1_x64-setup.exe
        \(realSHA)  artifacts/WetShaveJournal-1.4.1-arm64.pkg
        """

        let transport = MockUpdateTransport { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("api.github.com") {
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr.contains("/releases/latest") {
                let finalURL = URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.4.1")!
                let html = #"<div class="markdown-body"><h2>简体中文</h2><p>支持网页降级校验</p></div>"#
                return (Data(html.utf8), HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr.contains("/releases/expanded_assets/v1.4.1") {
                let assetsHTML = """
                <a href="/anbangabab-design/WetShaveJournal/releases/download/v1.4.1/WetShaveJournal-1.4.1-arm64.pkg">pkg</a>
                <a href="/anbangabab-design/WetShaveJournal/releases/download/v1.4.1/SHA256SUMS.txt">sums</a>
                """
                return (Data(assetsHTML.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr == "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.4.1/SHA256SUMS.txt" {
                let cdnURL = URL(string: "https://objects.githubusercontent.com/github-production-release-asset/SHA256SUMS.txt")!
                return (Data(sumsText.utf8), HTTPURLResponse(url: cdnURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        var openedURLs: [URL] = []
        let service = UpdateService(
            transport: transport,
            currentVersionProvider: { "1.4.0" },
            installerOpener: {
                openedURLs.append($0)
                return true
            },
            downloadsDirectoryProvider: { downloadsDir },
            persistPreferences: false
        )

        await service.checkForUpdates(manual: true)
        guard let release = service.availableRelease, let asset = release.matchedAsset else {
            return XCTFail("Expected web fallback to discover v1.4.1 with SHA256SUMS digest")
        }
        XCTAssertTrue(release.isFromWebFallback)
        XCTAssertTrue(release.hasTrustedDigest)
        XCTAssertEqual(asset.expectedSHA256Hex, realSHA)
        XCTAssertEqual(asset.size, 0)

        let okResp = HTTPURLResponse(
            url: URL(string: "https://release-assets.githubusercontent.com/WetShaveJournal-1.4.1-arm64.pkg")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!

        // 1. 篡改文件 -> SHA-256 校验失败，删除临时文件且绝不打开
        let tamperedStage = tempDir.appendingPathComponent("tampered.tmp")
        try Data("tampered-pkg-content".utf8).write(to: tamperedStage)
        let badRes = await service.finalizeDownloadedTempFile(stagingURL: tamperedStage, release: release, asset: asset, httpResponse: okResp)
        if case .failure(.digestMismatch) = badRes {} else {
            XCTFail("Expected digestMismatch for tampered payload, got \(badRes)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: tamperedStage.path))
        XCTAssertTrue(openedURLs.isEmpty)

        // 2. 正品文件 -> 校验通过，移动至 Downloads 并允许自动打开安装包
        let validStage = tempDir.appendingPathComponent("valid.tmp")
        try payload.write(to: validStage)
        let goodRes = await service.finalizeDownloadedTempFile(stagingURL: validStage, release: release, asset: asset, httpResponse: okResp)
        switch goodRes {
        case .success(let destURL):
            XCTAssertTrue(FileManager.default.fileExists(atPath: destURL.path))
            XCTAssertEqual(openedURLs, [destURL])
            if case .completed(let completedURL, let sha, let installerOpened) = service.downloadState {
                XCTAssertTrue(installerOpened)
                XCTAssertEqual(completedURL, destURL)
                XCTAssertEqual(sha, realSHA)
            } else {
                XCTFail("Expected .completed download state, got \(service.downloadState)")
            }
        case .failure(let err):
            XCTFail("Expected verification success, got \(err)")
        }

        // 3. 若直接传入无 digest 的网页降级 Release，下载前也能通过 SHA256SUMS.txt 补全摘要
        let undigestedAsset = GitHubReleaseAsset(
            name: asset.name,
            browserDownloadURL: asset.browserDownloadURL,
            size: 0,
            digest: nil
        )
        let undigestedRelease = release.withMatchedAsset(undigestedAsset)
        XCTAssertFalse(undigestedRelease.hasTrustedDigest)
        let resolved = await service.resolveTrustedReleaseForDownload(undigestedRelease)
        XCTAssertTrue(resolved.hasTrustedDigest)
        XCTAssertEqual(resolved.matchedAsset?.expectedSHA256Hex, realSHA)
    }

    func testWebFallbackRejectsUntrustedRedirectForSHA256Sums() async {
        let fakeSHA = String(repeating: "d", count: 64)
        let transport = MockUpdateTransport { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("api.github.com") {
                return (Data(), HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr.contains("/releases/latest") {
                let finalURL = URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.4.2")!
                let html = #"<div class="markdown-body"><p>notes</p></div>"#
                return (Data(html.utf8), HTTPURLResponse(url: finalURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr.contains("/releases/expanded_assets/v1.4.2") {
                let assetsHTML = #"<a href="/anbangabab-design/WetShaveJournal/releases/download/v1.4.2/WetShaveJournal-1.4.2-arm64.pkg">pkg</a>"#
                return (Data(assetsHTML.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if urlStr.hasSuffix("/SHA256SUMS.txt") {
                let evilURL = URL(string: "https://evil.example.com/SHA256SUMS.txt")!
                let body = "\(fakeSHA)  artifacts/WetShaveJournal-1.4.2-arm64.pkg\n"
                return (Data(body.utf8), HTTPURLResponse(url: evilURL, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(), HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        let service = UpdateService(
            transport: transport,
            currentVersionProvider: { "1.4.0" },
            installerOpener: { _ in
                XCTFail("Must never auto-open installer with untrusted checksum redirect")
                return false
            },
            persistPreferences: false
        )

        await service.checkForUpdates(manual: true)
        guard let release = service.availableRelease else {
            return XCTFail("Expected web fallback to discover v1.4.2")
        }
        XCTAssertFalse(release.hasTrustedDigest)

        await service.startDownload(for: release) { false }?.value
        if case .failed(let msg) = service.downloadState {
            XCTAssertTrue(msg.contains("SHA-256"))
        } else {
            XCTFail("Expected missingDigest failure when SHA256SUMS redirect is untrusted")
        }
    }

    // MARK: - R04 & S09: 统计引擎、编号配对与刀片估算口径

    func testS09NumberedSlotPairingAndBladeLongevityEstimationFlag() {
        let entries = [
            JournalEntry(
                id: "e1",
                date: "2025-12-31",
                fields: [
                    JournalField(label: "剃须刀1", value: "Blackbird"),
                    JournalField(label: "剃须刀2", value: "Overlander"),
                    JournalField(label: "刀片1", value: "Astra SP 1st"),
                    JournalField(label: "刀片2", value: "Feather 1st"),
                    JournalField(label: "过程", value: "顺横无痛BBS")
                ]
            ),
            JournalEntry(
                id: "e2",
                date: "2026-01-01",
                fields: [
                    JournalField(label: "剃须刀1", value: "Blackbird"),
                    JournalField(label: "刀片1", value: "Astra SP 2nd"),
                    JournalField(label: "过程", value: "3档顺2档逆微痛DFS 略拉扯")
                ]
            ),
            JournalEntry(
                id: "e3",
                date: "2026-01-01",
                fields: [
                    JournalField(label: "剃须刀", value: "Overlander"),
                    JournalField(label: "刀片", value: "Feather 2nd"),
                    JournalField(label: "过程", value: "顺刺痛CCS")
                ]
            )
        ]

        let db = JournalDatabase(entries: entries)
        let snapshot = StatisticsEngine.buildSnapshot(database: db, revision: 1, isEnglish: false)

        XCTAssertEqual(snapshot.totalEntries, 3)
        XCTAssertEqual(snapshot.bbsCount, 1)
        XCTAssertEqual(snapshot.painlessCount, 1)
        XCTAssertEqual(snapshot.monthlyTrend.map(\.month), ["2025-12", "2026-01"])

        // 确认同日多条记录的日历状态取最严重级别（微痛 + 刺痛 -> 刺痛）
        XCTAssertEqual(snapshot.calendarStatusByDate["2026-01-01"]?.count, 2)
        XCTAssertEqual(snapshot.calendarStatusByDate["2026-01-01"]?.worstSeverity, .stinging)

        // 确认编号槽位配对无交叉（Blackbird 只配 Astra SP，Overlander 只配 Feather）
        XCTAssertEqual(snapshot.comboStats.count, 2)
        XCTAssertTrue(snapshot.comboStats.contains(where: { $0.razorName == "Blackbird" && $0.bladeName == "Astra SP" && $0.uses == 2 }))
        XCTAssertTrue(snapshot.comboStats.contains(where: { $0.razorName == "Overlander" && $0.bladeName == "Feather" && $0.uses == 2 }))

        // 确认刀片寿命显式标注估算口径
        XCTAssertEqual(snapshot.bladeLongevityStats.count, 2)
        XCTAssertTrue(snapshot.bladeLongevityStats.allSatisfy(\.isEstimated))

        // ProcessParser 细节验证
        let p2 = snapshot.parsedProcessByEntryID["e2"]
        XCTAssertEqual(p2?.passes.count, 2)
        XCTAssertEqual(p2?.passes[0].setting, "3")
        XCTAssertEqual(p2?.passes[1].setting, "2")
        XCTAssertEqual(p2?.result, .dfs)
        XCTAssertEqual(p2?.irritation, .mild)
        XCTAssertEqual(p2?.note, "略拉扯")
    }

    func testDMGStrictlyPreferredOverPKGAndZIP() throws {
        let validDigest = "sha256:" + String(repeating: "c", count: 64)
        let apiJSON = """
        {
          "tag_name": "v1.4.1",
          "name": "v1.4.1",
          "body": "## 简体中文\\n测试 DMG 优先\\n\\n## English\\nDMG priority",
          "html_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.4.1",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "WetShaveJournal-1.4.1-arm64.pkg",
              "browser_download_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.4.1/WetShaveJournal-1.4.1-arm64.pkg",
              "size": 4096,
              "digest": "\(validDigest)"
            },
            {
              "name": "WetShaveJournal-1.4.1-arm64.dmg",
              "browser_download_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.4.1/WetShaveJournal-1.4.1-arm64.dmg",
              "size": 5120,
              "digest": "\(validDigest)"
            },
            {
              "name": "WetShaveJournal-1.4.1-x64-setup.exe",
              "browser_download_url": "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.4.1/WetShaveJournal-1.4.1-x64-setup.exe",
              "size": 8192,
              "digest": "\(validDigest)"
            }
          ]
        }
        """

        let info = try UpdateReleaseParser.decodeAPIRelease(Data(apiJSON.utf8))
        XCTAssertEqual(info.version, "1.4.1")
        XCTAssertEqual(info.matchedAsset?.name, "WetShaveJournal-1.4.1-arm64.dmg")
    }

    // MARK: - v1.4.7: Ed25519 发布者验签、RENAME_SWAP 原子交换与回滚、今日配装候选 ID 与统计严谨口径

    func testEd25519SignedSHA256SumsVerificationAndTamperRejection() throws {
        let privKey = Curve25519.Signing.PrivateKey()
        let pubB64 = privKey.publicKey.rawRepresentation.base64EncodedString()
        let sha = String(repeating: "e", count: 64)
        let dmgName = "WetShaveJournal-1.4.7-arm64.dmg"
        let baseBody = "\(sha)  \(dmgName)\n"
        let payload = try XCTUnwrap(UpdateSecurityPolicy.canonicalSignedChecksumPayload(from: baseBody, tagName: "v1.4.7"))
        let sigB64 = try privKey.signature(for: payload).base64EncodedString()
        let signedManifest = baseBody + "# WSJ-ED25519-SIG-V1: \(sigB64)\n"

        // 1. 合法 Ed25519 签名通过校验，且标准 parseSHA256Sums 仍兼容旧版读取
        XCTAssertEqual(
            UpdateSecurityPolicy.verifySignedSHA256Sums(signedManifest, tagName: "v1.4.7", matchingFileName: dmgName, publicKeyBase64: pubB64),
            .verified(sha256Hex: sha)
        )
        XCTAssertEqual(
            UpdateSecurityPolicy.parseSHA256Sums(signedManifest, matchingFileName: dmgName),
            sha
        )

        // 2. 跨版本重放（Tag 不一致）必须拒绝
        XCTAssertEqual(
            UpdateSecurityPolicy.verifySignedSHA256Sums(signedManifest, tagName: "v1.4.8", matchingFileName: dmgName, publicKeyBase64: pubB64),
            .invalidSignature
        )

        // 3. 篡改摘要行必须拒绝
        let tampered = signedManifest.replacingOccurrences(of: sha, with: String(repeating: "f", count: 64))
        XCTAssertEqual(
            UpdateSecurityPolicy.verifySignedSHA256Sums(tampered, tagName: "v1.4.7", matchingFileName: dmgName, publicKeyBase64: pubB64),
            .invalidSignature
        )

        // 4. 重复签名行必须拒绝
        let dupSig = signedManifest + "# WSJ-ED25519-SIG-V1: \(sigB64)\n"
        XCTAssertEqual(
            UpdateSecurityPolicy.verifySignedSHA256Sums(dupSig, tagName: "v1.4.7", matchingFileName: dmgName, publicKeyBase64: pubB64),
            .invalidSignature
        )

        // 5. 未签名清单返回 .unsigned（走 DMG 降级而不触发静默替换）
        XCTAssertEqual(
            UpdateSecurityPolicy.verifySignedSHA256Sums(baseBody, tagName: "v1.4.7", matchingFileName: dmgName, publicKeyBase64: pubB64),
            .unsigned(sha256Hex: sha)
        )
    }

    func testInPlaceAtomicSwapSuccessRollbackAndEd25519ServiceGate() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("wsj_swap_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func makeFakeApp(at url: URL, version: String) throws {
            let macosDir = url.appendingPathComponent("Contents/MacOS", isDirectory: true)
            try fm.createDirectory(at: macosDir, withIntermediateDirectories: true)
            let plist: [String: Any] = [
                "CFBundleIdentifier": InPlaceUpdateCore.expectedBundleIdentifier,
                "CFBundleExecutable": "WetShaveJournal",
                "CFBundleShortVersionString": version,
                "WSJReleaseVersion": version
            ]
            let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try plistData.write(to: url.appendingPathComponent("Contents/Info.plist"))
            let binURL = macosDir.appendingPathComponent("WetShaveJournal")
            try Data("#!/bin/sh\necho \(version)\n".utf8).write(to: binURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
            try Data(version.utf8).write(to: url.appendingPathComponent("VERSION_MARKER"))
        }

        // A. RENAME_SWAP 成功 + 启动健康回执 → 替换成功且旧备份被清理
        let appsDir = root.appendingPathComponent("AppsA", isDirectory: true)
        let stagingA = root.appendingPathComponent("StageA", isDirectory: true)
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        let targetA = appsDir.appendingPathComponent("WetShaveJournal.app", isDirectory: true)
        let stagedA = stagingA.appendingPathComponent("WetShaveJournal.app", isDirectory: true)
        let swapTempA = appsDir.appendingPathComponent(".WetShaveJournal.swap-A.app", isDirectory: true)
        try makeFakeApp(at: targetA, version: "1.4.6.2")
        try makeFakeApp(at: stagedA, version: "1.4.7")

        let txA = UpdateTransaction(
            transactionID: "tx-A",
            expectedVersion: "1.4.7",
            expectedBundleIdentifier: InPlaceUpdateCore.expectedBundleIdentifier,
            oldPID: 0,
            oldProcessStartMicros: 0,
            oldExecutablePath: "",
            targetAppPath: targetA.path,
            stagedAppPath: stagedA.path,
            stagingRootPath: stagingA.path,
            swapTempAppPath: swapTempA.path,
            verifiedDMGPath: root.appendingPathComponent("fake.dmg").path,
            receiptPath: root.appendingPathComponent("receiptA.json").path,
            outcomePath: root.appendingPathComponent("outcomeA.json").path,
            createdAtISO: "2026-12-04T00:00:00Z"
        )
        let outcomeA = await InPlaceUpdateCore.executeSwapTransaction(
            transaction: txA,
            copyApp: { try fm.copyItem(at: $0, to: $1) },
            verifyStagedApp: { await InPlaceUpdateCore.verifyStagedAppBundle(at: $0, expectedVersion: "1.4.7", runCodesignVerify: false) },
            launchNewApp: { _ in true },
            waitForStartupReceipt: {
                UpdateStartupReceipt(
                    transactionID: "tx-A",
                    launchedVersion: "1.4.7",
                    launchedBundleIdentifier: InPlaceUpdateCore.expectedBundleIdentifier,
                    launchedAppPath: targetA.standardizedFileURL.path,
                    launchedPID: 99999,
                    confirmedAtISO: "2026-12-04T00:00:01Z"
                )
            }
        )
        XCTAssertEqual(outcomeA.status, "succeeded")
        XCTAssertEqual(try String(contentsOf: targetA.appendingPathComponent("VERSION_MARKER"), encoding: .utf8), "1.4.7")
        XCTAssertFalse(fm.fileExists(atPath: swapTempA.path))
        XCTAssertFalse(fm.fileExists(atPath: stagingA.path))

        // B. 新版启动无回执（或版本错配）→ RENAME_SWAP 原子换回旧版 1.4.6.2，保留已校验 DMG
        let appsDirB = root.appendingPathComponent("AppsB", isDirectory: true)
        let stagingB = root.appendingPathComponent("StageB", isDirectory: true)
        try fm.createDirectory(at: appsDirB, withIntermediateDirectories: true)
        let targetB = appsDirB.appendingPathComponent("WetShaveJournal.app", isDirectory: true)
        let stagedB = stagingB.appendingPathComponent("WetShaveJournal.app", isDirectory: true)
        let swapTempB = appsDirB.appendingPathComponent(".WetShaveJournal.swap-B.app", isDirectory: true)
        let preservedDMG = root.appendingPathComponent("WetShaveJournal-1.4.7-arm64.dmg")
        try Data("verified-dmg".utf8).write(to: preservedDMG)
        try makeFakeApp(at: targetB, version: "1.4.6.2")
        try makeFakeApp(at: stagedB, version: "1.4.7")

        let txB = UpdateTransaction(
            transactionID: "tx-B",
            expectedVersion: "1.4.7",
            expectedBundleIdentifier: InPlaceUpdateCore.expectedBundleIdentifier,
            oldPID: 0,
            oldProcessStartMicros: 0,
            oldExecutablePath: "",
            targetAppPath: targetB.path,
            stagedAppPath: stagedB.path,
            stagingRootPath: stagingB.path,
            swapTempAppPath: swapTempB.path,
            verifiedDMGPath: preservedDMG.path,
            receiptPath: root.appendingPathComponent("receiptB.json").path,
            outcomePath: root.appendingPathComponent("outcomeB.json").path,
            createdAtISO: "2026-12-04T00:00:00Z"
        )
        let outcomeB = await InPlaceUpdateCore.executeSwapTransaction(
            transaction: txB,
            copyApp: { try fm.copyItem(at: $0, to: $1) },
            verifyStagedApp: { await InPlaceUpdateCore.verifyStagedAppBundle(at: $0, expectedVersion: "1.4.7", runCodesignVerify: false) },
            launchNewApp: { _ in true },
            waitForStartupReceipt: { nil }
        )
        XCTAssertEqual(outcomeB.status, "rolled_back")
        XCTAssertEqual(try String(contentsOf: targetB.appendingPathComponent("VERSION_MARKER"), encoding: .utf8), "1.4.6.2")
        XCTAssertTrue(fm.fileExists(atPath: preservedDMG.path))
        XCTAssertFalse(fm.fileExists(atPath: swapTempB.path))

        // C. UpdateService 发布者 Ed25519 门禁：签名篡改阻止安装；未签名降级 DMG；合法签名触发 Helper 并退出
        let priv = Curve25519.Signing.PrivateKey()
        let pubB64 = priv.publicKey.rawRepresentation.base64EncodedString()
        let dmgData = Data("signed-dmg-payload-1.4.7".utf8)
        let dmgSHA = SHA256.hash(data: dmgData).map { String(format: "%02x", $0) }.joined()
        let assetName = "WetShaveJournal-1.4.7-arm64.dmg"
        let dlURL = URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/download/v1.4.7/\(assetName)")!
        let htmlURL = URL(string: "https://github.com/anbangabab-design/WetShaveJournal/releases/tag/v1.4.7")!
        let asset = GitHubReleaseAsset(name: assetName, browserDownloadURL: dlURL.absoluteString, size: Int64(dmgData.count), digest: "sha256:\(dmgSHA)")
        let release = GitHubReleaseInfo(tagName: "v1.4.7", version: "1.4.7", title: "v1.4.7", body: "", htmlURL: htmlURL, matchedAsset: asset, downloadURL: dlURL)
        let checksumLine = "\(dmgSHA)  \(assetName)\n"
        let validSig = try priv.signature(for: XCTUnwrap(UpdateSecurityPolicy.canonicalSignedChecksumPayload(from: checksumLine, tagName: "v1.4.7"))).base64EncodedString()

        let helperDummy = root.appendingPathComponent("WetShaveJournalUpdater")
        try Data("#!/bin/sh\n".utf8).write(to: helperDummy)
        var manifestToServe = checksumLine + "# WSJ-ED25519-SIG-V1: \(validSig)\n"
        var launchedHelpers: [URL] = []
        var openedDMGs: [URL] = []
        var quitCount = 0

        let svc = UpdateService(
            transport: MockUpdateTransport { req in
                let cdn = URL(string: "https://objects.githubusercontent.com/SHA256SUMS.txt")!
                return (Data(manifestToServe.utf8), HTTPURLResponse(url: cdn, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            currentVersionProvider: { "1.4.6.2" },
            installerOpener: { openedDMGs.append($0); return true },
            applicationTerminator: { quitCount += 1 },
            downloadsDirectoryProvider: { root.appendingPathComponent("Downloads", isDirectory: true) },
            inPlaceEligibilityProvider: { .eligible(targetAppURL: targetA, helperURL: helperDummy) },
            publisherPublicKeyProvider: { pubB64 },
            inPlaceStager: { _, _, txID, baseDir in
                let stRoot = baseDir.appendingPathComponent("staging/\(txID)", isDirectory: true)
                let stApp = stRoot.appendingPathComponent("WetShaveJournal.app", isDirectory: true)
                try! makeFakeApp(at: stApp, version: "1.4.7")
                return .success((stApp, stRoot))
            },
            helperLauncher: { _, txURL in launchedHelpers.append(txURL) },
            updateBaseDirectoryProvider: { root.appendingPathComponent("UpdateBase", isDirectory: true) },
            persistPreferences: false
        )

        // C1. 非法签名 -> 拒绝安装，既不拉 Helper 也不开 DMG
        manifestToServe = checksumLine + "# WSJ-ED25519-SIG-V1: " + Data(repeating: 0, count: 64).base64EncodedString() + "\n"
        let st1 = root.appendingPathComponent("s1.tmp")
        try dmgData.write(to: st1)
        _ = try await svc.finalizeDownloadedTempFile(stagingURL: st1, release: release, asset: asset, httpResponse: nil, shouldQuitAfterOpening: { true }).get()
        if case .failed = svc.downloadState {} else { XCTFail("Expected .failed on invalid Ed25519 signature") }
        XCTAssertTrue(launchedHelpers.isEmpty)
        XCTAssertTrue(openedDMGs.isEmpty)
        XCTAssertEqual(quitCount, 0)

        // C2. 未签名 -> 降级打开已校验 DMG，不拉 Helper
        manifestToServe = checksumLine
        let st2 = root.appendingPathComponent("s2.tmp")
        try dmgData.write(to: st2)
        _ = try await svc.finalizeDownloadedTempFile(stagingURL: st2, release: release, asset: asset, httpResponse: nil, shouldQuitAfterOpening: { true }).get()
        XCTAssertTrue(launchedHelpers.isEmpty)
        XCTAssertEqual(openedDMGs.count, 1)
        XCTAssertEqual(quitCount, 1)

        // C3. 合法 Ed25519 签名 -> 静默解包、写事务、关弹窗后拉起 Helper 并退出
        openedDMGs.removeAll()
        quitCount = 0
        manifestToServe = checksumLine + "# WSJ-ED25519-SIG-V1: \(validSig)\n"
        svc.availableRelease = release
        let st3 = root.appendingPathComponent("s3.tmp")
        try dmgData.write(to: st3)
        _ = try await svc.finalizeDownloadedTempFile(stagingURL: st3, release: release, asset: asset, httpResponse: nil, shouldQuitAfterOpening: { true }).get()
        XCTAssertNil(svc.availableRelease)
        XCTAssertTrue(launchedHelpers.isEmpty, "Helper must wait until sheet dismissal completes")
        svc.updateSheetDidDismiss()
        XCTAssertEqual(launchedHelpers.count, 1)
        XCTAssertTrue(openedDMGs.isEmpty)
        XCTAssertEqual(quitCount, 1)
    }

    func testSetupAdvisorCodecRespectsCoreFourLocksBidirectionalCompatibilityAndCandidateIDs() throws {
        func makeItem(
            id: String,
            category: GearCategory,
            brand: String,
            name: String,
            model: String,
            razorType: RazorType? = nil,
            material: String? = nil,
            plateType: PlateType? = nil,
            gapOrSpec: String? = nil,
            bladeType: BladeType? = nil,
            status: GearStatus = .active
        ) -> GearItem {
            GearItem(
                id: id,
                category: category,
                canonicalKey: id,
                brand: brand,
                name: name,
                model: model,
                count: 6,
                lastUsedDate: "2026-01-01",
                rawKeys: [id],
                isPending: false,
                razorType: razorType,
                isAdjustable: false,
                isSlant: false,
                material: material,
                plateType: plateType,
                gapOrSpec: gapOrSpec,
                bladeType: bladeType,
                isSample: false,
                status: status
            )
        }

        let razorDE1 = makeItem(id: "r1", category: .razor, brand: "Blackland", name: "Blackland Blackbird", model: "Blackbird", razorType: .de, material: "钛合金", plateType: .sb, gapOrSpec: "0.85")
        let razorDE2 = makeItem(id: "r2", category: .razor, brand: "Blackland", name: "Blackland Blackbird", model: "Blackbird", razorType: .de, material: "黄铜", plateType: .oc, gapOrSpec: "1.10")
        let razorAC = makeItem(id: "r3", category: .razor, brand: "Blackland", name: "Blackland Vector", model: "Vector", razorType: .seAC)
        let bladeDE = makeItem(id: "b1", category: .blade, brand: "Astra", name: "Astra SP", model: "SP", bladeType: .de, status: .inStock)
        let bladeAC = makeItem(id: "b2", category: .blade, brand: "Feather", name: "Feather Pro", model: "Pro", bladeType: .ac, status: .inStock)
        let brush = makeItem(id: "br1", category: .brush, brand: "Simpson", name: "Simpson Chubby 2", model: "Chubby 2")
        let soap = makeItem(id: "s1", category: .soap, brand: "B&M", name: "Seville", model: "Seville")
        let bowl = makeItem(id: "bw1", category: .bowl, brand: "Captain's Choice", name: "Copper Bowl", model: "Copper Bowl")

        let eligible: [GearCategory: [GearItem]] = [
            .razor: [razorDE1, razorDE2, razorAC],
            .blade: [bladeDE, bladeAC],
            .brush: [brush],
            .soap: [soap],
            .bowl: [bowl]
        ]

        // 1. 核心四件 + 锁定 AC 刀片 -> 剃须刀候选自动收敛到 SE·AC，且不包含剃须碗
        let coreFour: Set<GearCategory> = [.razor, .blade, .brush, .soap]
        let reqLockedAC = SetupAdvisorCodec.buildRequest(
            requirement: "gentle shave",
            enabledCategories: coreFour,
            lockedItems: [.blade: bladeAC],
            eligibleByCategory: eligible,
            comboStats: [],
            isEnglish: true
        )
        XCTAssertEqual(reqLockedAC.candidatesByCategory[.razor]?.map(\.item.id), ["r3"])
        XCTAssertNil(reqLockedAC.candidatesByCategory[.blade])
        XCTAssertNil(reqLockedAC.candidatesByCategory[.bowl])

        // 即使模型越界试图篡改锁定刀片或填了未启用的剃须碗，客户端硬校验必须拦截
        let halluJSON = #"{"razorId":"R1","bladeId":"B1","brushId":"BR1","soapId":"S1","bowlId":"BW1","reason":"Matched AC setup"}"#
        let resAC = try SetupAdvisorCodec.resolveResponse(jsonString: halluJSON, request: reqLockedAC)
        XCTAssertEqual(resAC.selectedItems[.razor]?.id, "r3")
        XCTAssertNil(resAC.selectedItems[.blade], "Locked blade must not be overwritten")
        XCTAssertNil(resAC.selectedItems[.bowl], "Disabled category must not be returned")
        XCTAssertEqual(resAC.selectedItems[.brush]?.id, "br1")
        XCTAssertEqual(resAC.selectedItems[.soap]?.id, "s1")

        // 2. 同名不同材质/底板（Blackbird 钛 vs 黄铜）通过候选 ID R2 精准区分，绝不子串误选 R1
        let reqNoLock = SetupAdvisorCodec.buildRequest(
            requirement: "brass open comb",
            enabledCategories: coreFour,
            lockedItems: [:],
            eligibleByCategory: eligible,
            comboStats: [],
            isEnglish: true
        )
        let exactIDJSON = #"{"razorId":"R2","bladeId":"B1","brushId":"BR1","soapId":"S1","reason":"Picked brass OC Blackbird"}"#
        let resExact = try SetupAdvisorCodec.resolveResponse(jsonString: exactIDJSON, request: reqNoLock)
        XCTAssertEqual(resExact.selectedItems[.razor]?.id, "r2")
        XCTAssertEqual(resExact.selectedItems[.razor]?.material, "黄铜")
    }

    func testIntervalBucketsUseFullTimelineBeforeFiltering() {
        let dates = ["01", "02", "04", "07", "11", "16", "16"]
        let entries = dates.enumerated().map { index, day in
            JournalEntry(id: "e\(index)", date: "2026-12-\(day)", fields: [])
        }
        let snapshot = StatisticsEngine.buildSnapshot(
            database: JournalDatabase(entries: Array(entries.reversed())), revision: 1, isEnglish: true
        )
        let expected: [ShaveIntervalBucket?] = [nil, .daily, .oneDayGap, .twoDayGap, .threeDayGap, .fourPlusDays, .fourPlusDays]
        XCTAssertEqual(entries.map { snapshot.intervalByEntryID[$0.id] }, expected)
        XCTAssertNil(ShaveIntervalBucket(calendarDays: 0))
        XCTAssertEqual(snapshot.intervalBucketDistribution.map(\.name), ["Daily", "1-Day Gap", "2-Day Gap", "3-Day Gap", "4+ Days"])
        XCTAssertEqual(snapshot.intervalBucketDistribution.map(\.count), [1, 1, 1, 1, 1])
        var filters = JournalFilters()
        XCTAssertEqual(filters.apply(to: entries, snapshot: snapshot).count, 7)
        filters.searchText = "12-16"
        filters.interval = .fourPlusDays
        XCTAssertEqual(filters.apply(to: entries, snapshot: snapshot).map(\.id), ["e5", "e6"])
        filters.interval = .threeDayGap
        XCTAssertTrue(filters.apply(to: entries, snapshot: snapshot).isEmpty)
    }

    func testStatisticsEngineV147RigorousDenominatorsAttributionContinuousMonthsAndBladeCycles() {
        let entries = [
            // 2025-11-01：单刀单片，无痛 BBS，热敷是，记录 1st
            JournalEntry(id: "e1", date: "2025-11-01", fields: [
                JournalField(label: "剃须刀", value: "Blackbird"),
                JournalField(label: "刀片", value: "Astra SP 1st"),
                JournalField(label: "是否热敷", value: "是"),
                JournalField(label: "过程", value: "顺横无痛BBS")
            ]),
            // 2025-11-01 同日第二篇（测试去重日历日间隔 + 2nd + 无肤感记录不计入分母）
            JournalEntry(id: "e2", date: "2025-11-01", fields: [
                JournalField(label: "剃须刀", value: "Blackbird"),
                JournalField(label: "刀片", value: "Astra SP 2nd"),
                JournalField(label: "过程", value: "顺DFS")
            ]),
            // 2025-11-02（间隔 1 天）：3rd，微痛 DFS，热敷留空 -> 归入「未知」
            JournalEntry(id: "e3", date: "2025-11-02", fields: [
                JournalField(label: "剃须刀", value: "Blackbird"),
                JournalField(label: "刀片", value: "Astra SP 3rd"),
                JournalField(label: "过程", value: "顺横微痛DFS")
            ]),
            // 2026-01-05（跳过 2025-12 空白月！）：新 1st 封口前轮（完整 1 轮=3 次），双刀对比篇不可归因单品舒适度
            JournalEntry(id: "e4", date: "2026-01-05", fields: [
                JournalField(label: "剃须刀1", value: "Blackbird"),
                JournalField(label: "剃须刀2", value: "Overlander"),
                JournalField(label: "刀片1", value: "Astra SP 1st"),
                JournalField(label: "刀片2", value: "Feather 2nd"),
                JournalField(label: "过程", value: "顺横刺痛CCS")
            ]),
            // 2026-01-08（间隔 3 天）：Astra SP 2nd（进行中轮次=2）
            JournalEntry(id: "e5", date: "2026-01-08", fields: [
                JournalField(label: "剃须刀", value: "Blackbird"),
                JournalField(label: "刀片", value: "Astra SP 2nd"),
                JournalField(label: "过程", value: "顺横无痛BBS")
            ])
        ]

        let snapshot = StatisticsEngine.buildSnapshot(database: JournalDatabase(entries: entries), revision: 1, isEnglish: false)

        // 1. 连续月度序列补零，空白月 2025-12 频次为 0 且比率为 nil（折线断开）
        XCTAssertEqual(snapshot.monthlyTrend.map(\.month), ["2025-11", "2025-12", "2026-01"])
        let dec = snapshot.monthlyTrend[1]
        XCTAssertEqual(dec.count, 0)
        XCTAssertNil(dec.painlessRate)
        XCTAssertNil(dec.bbsRate)

        // 2. 单品舒适度严格归因：e4 双刀刺痛不计入 Blackbird 单品统计；e2 无肤感不计入肤感分母
        let bbComfort = snapshot.razorComfortStats.first { $0.displayName.contains("Blackbird") }
        XCTAssertEqual(bbComfort?.attributableShaves, 4) // e1, e2, e3, e5
        XCTAssertEqual(bbComfort?.validIrritationCount, 3) // e1(无痛), e3(微痛), e5(无痛)
        XCTAssertEqual(bbComfort?.painlessCount, 2)
        XCTAssertNil(snapshot.razorComfortStats.first { $0.displayName.contains("Overlander") })

        // 3. 去重日历日间隔：11-01→11-02 (1天), 11-02→01-05 (64天 -> 隔数日), 01-05→01-08 (3天)
        XCTAssertEqual(snapshot.intervalBucketDistribution.first(where: { $0.name == "日刮" })?.count, 1)
        XCTAssertEqual(snapshot.intervalBucketDistribution.first(where: { $0.name == "隔两日" })?.count, 1)
        XCTAssertEqual(snapshot.intervalBucketDistribution.first(where: { $0.name == "隔数日" })?.count, 1)

        // 4. 刀片寿命严格区分完整轮次 vs 进行中轮次
        let astra = snapshot.bladeLongevityStats.first { $0.bladeName == "Astra SP" }
        XCTAssertEqual(astra?.completedCycleCount, 1)
        XCTAssertEqual(astra?.avgCompletedCycleUses, 3.0)
        XCTAssertEqual(astra?.inProgressUseCount, 2)
        XCTAssertEqual(astra?.validIrritationCount, 3) // e1, e3, e5 (单刀片可归因且有肤感)
        XCTAssertEqual(astra?.painlessCount, 2)

        // 5. 习惯对比包含显式「未知」桶
        XCTAssertTrue(snapshot.habitComfortStats.contains { $0.groupID == "hotTowel" && $0.bucket == "unknown" && $0.totalCount == 4 })
        XCTAssertTrue(snapshot.habitComfortStats.contains { $0.groupID == "hotTowel" && $0.bucket == "yes" && $0.painlessCount == 1 })
    }
}
