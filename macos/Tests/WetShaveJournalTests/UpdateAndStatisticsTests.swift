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
}
