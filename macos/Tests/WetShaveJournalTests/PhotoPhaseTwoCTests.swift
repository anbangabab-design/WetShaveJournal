import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import WetShaveJournal

private final class ScriptedInboxAITransport: AIClientTransport, @unchecked Sendable {
    struct CallRecord {
        let index: Int
        let bodyText: String
    }

    private let lock = NSLock()
    private var handlers: [(@Sendable (URLRequest) async throws -> (Data, URLResponse))]
    private(set) var callCount: Int = 0
    private(set) var recordedBodies: [String] = []
    private(set) var maxConcurrentCalls: Int = 0
    private var activeCalls: Int = 0

    init(handlers: [@Sendable (URLRequest) async throws -> (Data, URLResponse)]) {
        self.handlers = handlers
    }

    func data(for request: URLRequest, timeout: TimeInterval, resourceTimeout: TimeInterval) async throws -> (Data, URLResponse) {
        let handler: (@Sendable (URLRequest) async throws -> (Data, URLResponse)) = try lock.withLock {
            activeCalls += 1
            maxConcurrentCalls = max(maxConcurrentCalls, activeCalls)
            callCount += 1
            if let body = request.httpBody, let text = String(data: body, encoding: .utf8) {
                recordedBodies.append(text)
            }
            if handlers.isEmpty {
                activeCalls -= 1
                throw AIClientError.invalidResponse
            }
            return handlers.removeFirst()
        }

        defer {
            lock.withLock {
                activeCalls -= 1
            }
        }
        return try await handler(request)
    }
}

private final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var delays: [TimeInterval] = []

    func record(_ delay: TimeInterval) {
        lock.lock()
        delays.append(delay)
        lock.unlock()
    }
}

@MainActor
final class PhotoPhaseTwoCTests: XCTestCase {
    private func tempDir(_ prefix: String = "wsj-p2c-") throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/" + prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeImageData(width: Int = 240, height: Int = 240, r: CGFloat, g: CGFloat, b: CGFloat) throws -> Data {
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

    private func writePNG(to url: URL, r: CGFloat, g: CGFloat, b: CGFloat) throws -> Data {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try makeImageData(r: r, g: g, b: b)
        try data.write(to: url)
        return data
    }

    private func makeChatResponse(url: URL, statusCode: Int = 200, headers: [String: String] = [:], content: String) throws -> (Data, URLResponse) {
        let payload: [String: Any] = [
            "model": "gemini-2.5-flash",
            "choices": [["message": ["content": content]]]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let http = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: headers))
        return (data, http)
    }

    private func readyAIConfig() -> AIConfig {
        var cfg = AIConfig()
        cfg.enabled = true
        cfg.baseURL = "http://127.0.0.1:8045/v1"
        cfg.model = "gemini-2.5-flash"
        cfg.apiKey = "test-key"
        return cfg
    }

    // MARK: - 1. 联系表响应严格校验（重复格号 / 越界 ID / 漏答 / 弃权 / 有效命中）

    func testContactSheetResponseValidationDuplicateOutOfBoundsMissingAbstainAndValid() throws {
        let json = """
        {
          "matches": [
            {"cell": 1, "candidate_id": "G1", "abstain": false, "reason": "Printed Blutt BR-1 0.99", "confidence": 0.94},
            {"cell": 2, "candidate_id": "G2", "abstain": false, "reason": "First entry for cell 2", "confidence": 0.80},
            {"cell": 2, "candidate_id": "G3", "abstain": false, "reason": "Duplicate cell 2", "confidence": 0.70},
            {"cell": 3, "candidate_id": "G999", "abstain": false, "reason": "Invented out-of-bounds ID", "confidence": 0.99},
            {"cell": 4, "candidate_id": null, "abstain": true, "reason": "Multiple items in frame", "confidence": 0.25, "needs_single_check": true},
            {"cell": 6, "candidate_id": "g2", "abstain": false, "reason": "Visible MDC Fougere label", "confidence": 0.87}
          ]
        }
        """

        let outcomes = try ContactSheetResponseParser.parse(
            content: json,
            expectedCells: [1, 2, 3, 4, 5, 6],
            validCandidateIDs: ["G1", "G2", "G3"]
        )

        XCTAssertEqual(outcomes[1], .matched(candidateID: "G1", reason: "Printed Blutt BR-1 0.99", confidence: 0.94, needsSingleCheck: false))
        XCTAssertEqual(outcomes[2], .invalidDuplicateCell(cell: 2))
        XCTAssertEqual(outcomes[3], .invalidOutOfBoundsID(cell: 3, rawID: "G999"))
        XCTAssertEqual(outcomes[4], .abstained(reason: "Multiple items in frame", confidence: 0.25, needsSingleCheck: true))
        XCTAssertEqual(outcomes[5], .invalidMissingCell(cell: 5))
        XCTAssertEqual(outcomes[6], .matched(candidateID: "G2", reason: "Visible MDC Fougere label", confidence: 0.87, needsSingleCheck: false))

        // 单图复判响应校验
        let singleValid = try ContactSheetResponseParser.parseSinglePhoto(
            content: #"{"candidate_id":"G3","abstain":false,"reason":"Clear engraving","confidence":0.91}"#,
            validCandidateIDs: ["G1", "G2", "G3"]
        )
        XCTAssertEqual(singleValid, .matched(candidateID: "G3", reason: "Clear engraving", confidence: 0.91, needsSingleCheck: false))

        let singleOut = try ContactSheetResponseParser.parseSinglePhoto(
            content: #"{"candidate_id":"G42","abstain":false,"reason":"Hallucinated","confidence":0.95}"#,
            validCandidateIDs: ["G1", "G2", "G3"]
        )
        XCTAssertEqual(singleOut, .invalidOutOfBoundsID(cell: 1, rawID: "G42"))

        let singleAbstain = try ContactSheetResponseParser.parseSinglePhoto(
            content: #"{"candidate_id":null,"abstain":true,"reason":"Too blurry"}"#,
            validCandidateIDs: ["G1", "G2"]
        )
        XCTAssertEqual(singleAbstain, .abstained(reason: "Too blurry", confidence: nil, needsSingleCheck: false))
    }

    // MARK: - 2. 本地 OCR 唯一证据规则与 2×3 编号联系表合成

    func testLocalOCRUniqueEvidenceVsAmbiguousVariantAndContactSheetRender() throws {
        let dir = try tempDir("wsj-p2c-ocr-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: try tempDir(), loadUserPreferences: false)
        try store.updateGearItem(
            rawKeys: [],
            category: .razor,
            newOverride: GearOverride(brand: "Blutt", name: "Blutt BR-1 0.86", model: "BR-1 0.86", gapOrSpec: "0.86", status: .active)
        ).get()
        try store.updateGearItem(
            rawKeys: [],
            category: .razor,
            newOverride: GearOverride(brand: "Blutt", name: "Blutt BR-1 0.99", model: "BR-1 0.99", gapOrSpec: "0.99", status: .active)
        ).get()

        let razors = store.gearItems(for: .razor)

        // 含唯一刀隙规格 -> 唯一命中 BR-1 0.99
        let unique = LocalGearOCRMatcher.match(ocrLines: ["Blutt Rasur", "BR-1", "0.99"], against: razors)
        XCTAssertEqual(unique.uniqueMatch?.item.model, "BR-1 0.99")

        // 缺少刀隙规格 -> 同款变体难分，绝不强行唯一预填，留给联系表 / 人工复核
        let ambiguous = LocalGearOCRMatcher.match(ocrLines: ["Blutt Rasur", "BR-1"], against: razors)
        XCTAssertNil(ambiguous.uniqueMatch)
        XCTAssertEqual(ambiguous.rankedRelevantIDs.count, 2)

        // 2×3 编号联系表渲染（6 张图）
        var cells: [ContactSheetCellInput] = []
        for i in 1...6 {
            let img = try makeImageData(width: 300, height: 200, r: CGFloat(i) / 7.0, g: 0.4, b: 0.6)
            cells.append(ContactSheetCellInput(cellNumber: i, itemID: "id-\(i)", imageData: img))
        }
        let sheet = try ContactSheetBuilder.render(cells: cells)
        XCTAssertEqual(sheet.cellCount, 6)
        XCTAssertEqual(sheet.width, 20 * 2 + 3 * 480 + 2 * 12)
        XCTAssertEqual(sheet.height, 20 * 2 + 2 * 480 + 12)
        XCTAssertTrue(sheet.dataURL.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertNotNil(PhotoStorageService.decodeImage(from: sheet.jpegData, maxPixels: 512))
    }

    // MARK: - 3. 并发=1、限流 Retry-After 退避、超时拆小、暂停与重启恢复

    func testRateLimitBackoffTimeoutSplitPauseAndRestartResume() async throws {
        let dir = try tempDir("wsj-p2c-runner-")
        let cache = try tempDir("wsj-p2c-cache-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: cache, loadUserPreferences: false)
        try store.updateGearItem(
            rawKeys: [],
            category: .soap,
            newOverride: GearOverride(brand: "Martin de Candre", name: "MDC Fougere", model: "Fougere", status: .active)
        ).get()
        let allGear = store.gearItems(for: .soap)

        let service = PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage)
        try service.ensureInboxDirectoryExists()

        for i in 1...8 {
            let fileURL = service.inboxDirectoryURL.appendingPathComponent("img_\(i).png")
            _ = try writePNG(to: fileURL, r: CGFloat(i) / 9.0, g: 0.3, b: 0.5)
        }

        let sleepRecorder = SleepRecorder()
        let endpointURL = URL(string: "http://127.0.0.1:8045/v1/chat/completions")!
        var pauseTrigger: (@MainActor () -> Void)? = nil

        let transport = ScriptedInboxAITransport(handlers: [
            // 第 1 次请求（6 张批次）：返回 429 + Retry-After: 7
            { _ in
                let errBody = Data(#"{"error":{"message":"rate limit"}}"#.utf8)
                let resp = HTTPURLResponse(url: endpointURL, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "7"])!
                return (errBody, resp)
            },
            // 第 2 次请求（同一 6 张批次重试）：超时 -> 拆分为 3 + 3
            { _ in
                throw URLError(.timedOut)
            },
            // 第 3 次请求（拆出的前 3 张批次）：成功返回，并在返回前触发暂停 -> 停止派发后续批次
            { _ in
                await MainActor.run { pauseTrigger?() }
                let json = #"{"matches":[{"cell":1,"candidate_id":"G1","abstain":false,"reason":"Match 1","confidence":0.9},{"cell":2,"candidate_id":"G1","abstain":false,"reason":"Match 2","confidence":0.85},{"cell":3,"candidate_id":null,"abstain":true,"reason":"Unclear","confidence":0.2}]}"#
                let payload = try JSONSerialization.data(withJSONObject: ["model": "gemini-2.5-flash", "choices": [["message": ["content": json]]]])
                let resp = HTTPURLResponse(url: endpointURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (payload, resp)
            }
        ])

        let engine = PhotoInboxMatcherEngine(
            service: service,
            aiClient: AIClient(transport: transport),
            sleepAction: { delay in sleepRecorder.record(delay) },
            ocrProvider: { _ in [] }
        )
        pauseTrigger = { engine.pause() }

        let scan = engine.scanInbox()
        XCTAssertEqual(scan.addedCount, 8)

        engine.startRecognition(allGearItems: allGear, photoAttachments: nil, aiConfig: readyAIConfig())
        await engine.waitUntilIdle()

        // 并发固定 = 1，429 按服务端 Retry-After=7 退避，超时拆小为 3+3，暂停后不再派发其余批次
        XCTAssertEqual(transport.maxConcurrentCalls, 1)
        XCTAssertEqual(transport.callCount, 3)
        XCTAssertEqual(sleepRecorder.delays, [7.0])
        XCTAssertTrue(engine.isPaused)

        let reviewedCount = engine.state.items.filter { $0.status == .needsReview }.count
        let pendingCount = engine.state.items.filter { $0.status == .pending }.count
        XCTAssertEqual(reviewedCount, 3)
        XCTAssertEqual(pendingCount, 5)

        // 模拟应用在某项处于 `.recognizing` 时意外退出，重启后从 photo_inbox_state.json 恢复续跑
        var simulatedCrashState = service.loadState()
        if let firstPendingIdx = simulatedCrashState.items.firstIndex(where: { $0.status == .pending }) {
            simulatedCrashState.items[firstPendingIdx].status = .recognizing
        }
        try service.saveState(simulatedCrashState)

        let resumeTransport = ScriptedInboxAITransport(handlers: [
            // 重启续跑只需处理剩下的 5 张（1 批 5 张），绝不重复跑已完成的 3 张
            { _ in
                let json = #"{"matches":[{"cell":1,"candidate_id":"G1","abstain":false,"reason":"R1"},{"cell":2,"candidate_id":"G1","abstain":false,"reason":"R2"},{"cell":3,"candidate_id":"G1","abstain":false,"reason":"R3"},{"cell":4,"candidate_id":"G1","abstain":false,"reason":"R4"},{"cell":5,"candidate_id":"G1","abstain":false,"reason":"R5"}]}"#
                let payload = try JSONSerialization.data(withJSONObject: ["model": "gemini-2.5-flash", "choices": [["message": ["content": json]]]])
                let resp = HTTPURLResponse(url: endpointURL, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (payload, resp)
            }
        ])

        let restartedEngine = PhotoInboxMatcherEngine(
            service: PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage),
            aiClient: AIClient(transport: resumeTransport),
            sleepAction: { _ in },
            ocrProvider: { _ in [] }
        )
        XCTAssertEqual(restartedEngine.state.items.filter { $0.status == .recognizing }.count, 0)
        XCTAssertEqual(restartedEngine.state.items.filter { $0.status == .needsReview }.count, 3)
        XCTAssertEqual(restartedEngine.state.items.filter { $0.status == .pending }.count, 5)

        restartedEngine.startRecognition(allGearItems: allGear, photoAttachments: nil, aiConfig: readyAIConfig())
        await restartedEngine.waitUntilIdle()

        XCTAssertEqual(resumeTransport.callCount, 1)
        XCTAssertEqual(restartedEngine.state.items.filter { $0.status == .needsReview }.count, 8)
    }

    // MARK: - 4. 扫描跳过规则与拖入原件留在原位

    func testInboxScanningSkipsProcessedHiddenTmpAndDroppedOriginalsStayUntouched() throws {
        let dir = try tempDir("wsj-p2c-scan-")
        let extDir = try tempDir("wsj-p2c-desktop-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: try tempDir(), loadUserPreferences: false)
        try store.updateGearItem(
            rawKeys: [],
            category: .brush,
            newOverride: GearOverride(brand: "Shavemac", name: "Shavemac 26mm", model: "26mm", status: .active)
        ).get()
        let brush = try XCTUnwrap(store.gearItems(for: .brush).first)

        let service = PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage)
        try service.ensureInboxDirectoryExists()

        let inboxPhoto = service.inboxDirectoryURL.appendingPathComponent("brush.png")
        _ = try writePNG(to: inboxPhoto, r: 0.2, g: 0.6, b: 0.7)
        _ = try writePNG(to: service.inboxDirectoryURL.appendingPathComponent(".hidden.png"), r: 0.1, g: 0.1, b: 0.1)
        try Data("partial".utf8).write(to: service.inboxDirectoryURL.appendingPathComponent("uploading.tmp"))
        _ = try writePNG(to: service.processedDirectoryURL.appendingPathComponent("already_done.png"), r: 0.8, g: 0.8, b: 0.1)

        var state = service.loadState()
        let scanSummary = try service.scanInboxDirectory(into: &state)
        XCTAssertEqual(scanSummary.addedCount, 1)
        XCTAssertEqual(state.items.first?.originalFilename, "brush.png")
        XCTAssertEqual(state.items.first?.sourceKind, .inbox)

        // 外部拖入一张照片
        let droppedPhoto = extDir.appendingPathComponent("desktop_brush.png")
        let droppedBytes = try writePNG(to: droppedPhoto, r: 0.9, g: 0.4, b: 0.2)
        let dropSummary = try service.enqueueFiles([droppedPhoto], sourceKind: .dropped, into: &state)
        XCTAssertEqual(dropSummary.addedCount, 1)

        for idx in state.items.indices {
            state.items[idx].manualSelection = PhotoInboxTargetSelection.from(item: brush)
            state.items[idx].status = .confirmed
        }

        let commit = service.commitConfirmedItems(in: &state, store: store)
        XCTAssertEqual(commit.committedCount, 2)
        XCTAssertEqual(commit.archivedCount, 1)
        XCTAssertEqual(commit.keptInPlaceCount, 1)

        // PhotoInbox 原件已移动至 PhotoInbox/已处理/，外部拖入原件仍在原处且内容不变
        XCTAssertFalse(FileManager.default.fileExists(atPath: inboxPhoto.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.processedDirectoryURL.appendingPathComponent("brush.png").path))
        XCTAssertEqual(try Data(contentsOf: droppedPhoto), droppedBytes)
        XCTAssertEqual(store.gearPhotoHashes(for: brush).count, 2)
    }

    // MARK: - 5. 同名归档保留两份绝不覆盖 & 跨卷安全复制校验流

    func testArchiveSameNameCollisionPreservesBothFilesAndCrossVolumeSafeCopy() throws {
        let dir = try tempDir("wsj-p2c-collision-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: try tempDir(), loadUserPreferences: false)
        try store.updateGearItem(
            rawKeys: [],
            category: .soap,
            newOverride: GearOverride(brand: "B&M", name: "Seville", model: "Seville", status: .active)
        ).get()
        let soap = try XCTUnwrap(store.gearItems(for: .soap).first)

        let service = PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage)
        try service.ensureInboxDirectoryExists()

        // 预先在 PhotoInbox/已处理/ 放一个同名文件 soap.png
        let existingArchivedURL = service.processedDirectoryURL.appendingPathComponent("soap.png")
        let existingBytes = try writePNG(to: existingArchivedURL, r: 0.1, g: 0.1, b: 0.9)

        // 第 1 次归档同名 soap.png（不同内容）-> 应加短哈希保留两份
        let inboxSoapURL = service.inboxDirectoryURL.appendingPathComponent("soap.png")
        let incomingBytes = try writePNG(to: inboxSoapURL, r: 0.9, g: 0.1, b: 0.1)
        let incomingSHA = PhotoStorageService.digest(incomingBytes)

        var state = service.loadState()
        _ = try service.scanInboxDirectory(into: &state)
        state.items[0].manualSelection = PhotoInboxTargetSelection.from(item: soap)
        state.items[0].status = .confirmed

        let firstCommit = service.commitConfirmedItems(in: &state, store: store, forceCrossVolumeCopy: false)
        XCTAssertEqual(firstCommit.archivedCount, 1)

        let expectedShortHashURL = service.processedDirectoryURL.appendingPathComponent("soap_\(String(incomingSHA.prefix(8))).png")
        XCTAssertEqual(try Data(contentsOf: existingArchivedURL), existingBytes, "Existing archived file must never be overwritten")
        XCTAssertEqual(try Data(contentsOf: expectedShortHashURL), incomingBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inboxSoapURL.path))

        // 第 2 次放入完全相同字节的同名 soap.png，走跨卷安全流（临时副本 -> 校验哈希 -> 原子改名 -> 删源文件）-> 加序号 _2 保留三份
        try incomingBytes.write(to: inboxSoapURL)
        _ = try service.scanInboxDirectory(into: &state)
        let secondIdx = try XCTUnwrap(state.items.indices.last)
        state.items[secondIdx].manualSelection = PhotoInboxTargetSelection.from(item: soap)
        state.items[secondIdx].status = .confirmed

        let secondCommit = service.commitConfirmedItems(in: &state, store: store, forceCrossVolumeCopy: true)
        XCTAssertEqual(secondCommit.archivedCount, 1)

        let expectedNumberedURL = service.processedDirectoryURL.appendingPathComponent("soap_\(String(incomingSHA.prefix(8)))_2.png")
        XCTAssertEqual(try Data(contentsOf: existingArchivedURL), existingBytes)
        XCTAssertEqual(try Data(contentsOf: expectedShortHashURL), incomingBytes)
        XCTAssertEqual(try Data(contentsOf: expectedNumberedURL), incomingBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inboxSoapURL.path))
    }

    // MARK: - 6. 原文件被替换或归档移动失败 -> 标为「已绑定·待归档」且重启后独立重试不重绑

    func testSourceReplacedOrMoveFailedMarksBoundPendingArchiveAndIndependentRetry() async throws {
        let dir = try tempDir("wsj-p2c-retry-archive-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: try tempDir(), loadUserPreferences: false)
        try store.updateGearItem(
            rawKeys: [],
            category: .razor,
            newOverride: GearOverride(brand: "Blackland", name: "Blackbird Ti", model: "Blackbird Ti", status: .active)
        ).get()
        let razor = try XCTUnwrap(store.gearItems(for: .razor).first)

        let service = PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage)
        try service.ensureInboxDirectoryExists()

        let file1 = service.inboxDirectoryURL.appendingPathComponent("replaced.png")
        let file2 = service.inboxDirectoryURL.appendingPathComponent("blocked.png")
        let originalBytes1 = try writePNG(to: file1, r: 0.7, g: 0.2, b: 0.2)
        let originalBytes2 = try writePNG(to: file2, r: 0.2, g: 0.7, b: 0.2)

        var state = service.loadState()
        _ = try service.scanInboxDirectory(into: &state)
        XCTAssertEqual(state.items.count, 2)
        for idx in state.items.indices {
            state.items[idx].manualSelection = PhotoInboxTargetSelection.from(item: razor)
            state.items[idx].status = .confirmed
        }

        // 模拟：file1 原文件在提交前被替换成新内容；同时用同名普通文件阻塞 `PhotoInbox/已处理` 导致移动失败
        let tamperedBytes = try makeImageData(r: 0.95, g: 0.95, b: 0.05)
        try tamperedBytes.write(to: file1)
        try Data("block".utf8).write(to: service.processedDirectoryURL)

        let commit = service.commitConfirmedItems(in: &state, store: store)
        XCTAssertEqual(commit.committedCount, 2)
        XCTAssertEqual(commit.archivedCount, 0)
        XCTAssertEqual(commit.pendingArchiveCount, 2)

        // 照片已成功绑定到器材，但两个收件箱原件均未丢失且状态为 `.boundPendingArchive`
        XCTAssertEqual(store.gearPhotoHashes(for: razor).count, 2)
        XCTAssertTrue(state.items.allSatisfy { $0.status == .boundPendingArchive })
        XCTAssertEqual(try Data(contentsOf: file1), tamperedBytes)
        XCTAssertEqual(try Data(contentsOf: file2), originalBytes2)

        // 模拟应用重启：重新加载 state，启动识别不应重复识别或重复绑定 `.boundPendingArchive`
        let journalBytesBeforeRestart = try Data(contentsOf: store.journalFileURL)
        let zeroCallTransport = ScriptedInboxAITransport(handlers: [])
        let restartedEngine = PhotoInboxMatcherEngine(
            service: PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage),
            aiClient: AIClient(transport: zeroCallTransport),
            ocrProvider: { _ in [] }
        )
        XCTAssertTrue(restartedEngine.state.items.allSatisfy { $0.status == .boundPendingArchive })

        restartedEngine.startRecognition(allGearItems: [razor], photoAttachments: store.database.photoAttachments, aiConfig: readyAIConfig())
        await restartedEngine.waitUntilIdle()
        XCTAssertEqual(zeroCallTransport.callCount, 0)
        XCTAssertEqual(try Data(contentsOf: store.journalFileURL), journalBytesBeforeRestart)

        // 解除 `已处理` 阻塞但尚未还原 file1 -> 独立重试归档应仅归档 file2，file1 仍因哈希不一致保留 `.boundPendingArchive`
        try FileManager.default.removeItem(at: service.processedDirectoryURL)
        let partialRetry = restartedEngine.service.retryPendingArchives(in: &restartedEngine.state)
        XCTAssertEqual(partialRetry.archivedCount, 1)
        XCTAssertEqual(partialRetry.stillPendingCount, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.processedDirectoryURL.appendingPathComponent("blocked.png").path))
        XCTAssertEqual(try Data(contentsOf: file1), tamperedBytes)

        // 还原 file1 原始字节后再次独立重试 -> 补归档成功，且 journal.json 未发生重复绑定写入
        try originalBytes1.write(to: file1)
        let finalRetry = restartedEngine.service.retryPendingArchives(in: &restartedEngine.state)
        XCTAssertEqual(finalRetry.archivedCount, 1)
        XCTAssertEqual(finalRetry.stillPendingCount, 0)
        XCTAssertTrue(restartedEngine.state.items.allSatisfy { $0.status == .archived })
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.processedDirectoryURL.appendingPathComponent("replaced.png").path))
        XCTAssertEqual(try Data(contentsOf: store.journalFileURL), journalBytesBeforeRestart)
    }

    // MARK: - 7. 提交前最新器材库重验（已合并退回复核）与主图默认追加/勾选替换

    func testPreSubmitRevalidationDemotesMergedTargetAndRespectsReplaceCoverFlag() throws {
        let dir = try tempDir("wsj-p2c-revalidate-")
        let extDir = try tempDir("wsj-p2c-ext-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: try tempDir(), loadUserPreferences: false)

        try store.upsertEntry(JournalEntry(id: "e1", date: "2026-11-01", fields: [
            JournalField(label: "剃须皂", value: "Soap Old"),
            JournalField(label: "须后", value: "Aftershave C")
        ])).get()
        try store.upsertEntry(JournalEntry(id: "e2", date: "2026-11-02", fields: [
            JournalField(label: "剃须皂", value: "Soap Target")
        ])).get()

        let soapOld = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Old" }))
        let soapTarget = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Target" }))
        let afterC = try XCTUnwrap(store.gearItems(for: .afterShave).first(where: { $0.name == "Aftershave C" }))

        // Aftershave C 已有主图 existingHash
        let existingCoverURL = extDir.appendingPathComponent("existing.png")
        _ = try writePNG(to: existingCoverURL, r: 0.1, g: 0.5, b: 0.9)
        let existingHash = try XCTUnwrap(store.attachPhotos(urls: [existingCoverURL], toGear: afterC).get().first)
        XCTAssertEqual(store.gearCoverPhotoHash(for: afterC), existingHash)

        let service = PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage)
        let photoForOld = extDir.appendingPathComponent("for_old.png")
        let photoAppend = extDir.appendingPathComponent("append.png")
        let photoReplace = extDir.appendingPathComponent("replace.png")
        _ = try writePNG(to: photoForOld, r: 0.8, g: 0.2, b: 0.2)
        _ = try writePNG(to: photoAppend, r: 0.2, g: 0.8, b: 0.2)
        _ = try writePNG(to: photoReplace, r: 0.9, g: 0.7, b: 0.1)

        var state = service.loadState()
        _ = try service.enqueueFiles([photoForOld, photoAppend, photoReplace], sourceKind: .dropped, into: &state)

        // Item 0 选 Soap Old；Item 1 选 Aftershave C（默认 replaceExistingCover = false，追加不替换主图）
        state.items[0].manualSelection = PhotoInboxTargetSelection.from(item: soapOld)
        state.items[0].status = .confirmed
        state.items[1].manualSelection = PhotoInboxTargetSelection.from(item: afterC)
        state.items[1].replaceExistingCover = false
        state.items[1].status = .confirmed
        state.items[2].manualSelection = PhotoInboxTargetSelection.from(item: afterC)
        state.items[2].replaceExistingCover = true
        state.items[2].status = .needsReview

        // 在提交前把 Soap Old 合并到 Soap Target
        try store.mergeGearItem(source: soapOld, into: soapTarget).get()

        let firstCommit = service.commitConfirmedItems(in: &state, store: store)
        XCTAssertEqual(firstCommit.demotedForReviewCount, 1)
        XCTAssertEqual(firstCommit.committedCount, 1)

        // Item 0 因已合并被退回复核，Soap Target 未被悄悄绑图
        XCTAssertEqual(state.items[0].status, .needsReview)
        XCTAssertNotNil(state.items[0].errorMessage)
        let mergedSoap = try XCTUnwrap(store.gearItems(for: .soap).first(where: { $0.name == "Soap Target" }))
        XCTAssertTrue(store.gearPhotoHashes(for: mergedSoap).isEmpty)

        // Item 1 追加至 Aftershave C，原主图 existingHash 保持不变
        XCTAssertEqual(store.gearCoverPhotoHash(for: afterC), existingHash)
        XCTAssertEqual(store.gearPhotoHashes(for: afterC).count, 2)

        // 确认 Item 2（replaceExistingCover = true）提交 -> 主图切换为 Item 2
        state.items[2].status = .confirmed
        let replaceHash = state.items[2].managedPhotoHash
        let secondCommit = service.commitConfirmedItems(in: &state, store: store)
        XCTAssertEqual(secondCommit.committedCount, 1)
        XCTAssertEqual(store.gearCoverPhotoHash(for: afterC), replaceHash)
        XCTAssertEqual(store.gearPhotoHashes(for: afterC).count, 3)
    }

    // MARK: - 8. 未配置 AI 纯手工/本地 OCR 流程 & 超时重试上限终止

    func testUnconfiguredAIManualFlowAndTimeoutRetryCapExhaustion() async throws {
        let dir = try tempDir("wsj-p2c-noai-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: try tempDir(), loadUserPreferences: false)
        try store.updateGearItem(
            rawKeys: [],
            category: .soap,
            newOverride: GearOverride(brand: "Martin de Candre", name: "MDC Absinthe", model: "Absinthe", status: .active)
        ).get()
        let allGear = store.gearItems(for: .soap)

        let service = PhotoInboxService(dataDirectoryURL: dir, photoStorage: store.photoStorage)
        try service.ensureInboxDirectoryExists()
        _ = try writePNG(to: service.inboxDirectoryURL.appendingPathComponent("s1.png"), r: 0.3, g: 0.7, b: 0.3)
        _ = try writePNG(to: service.inboxDirectoryURL.appendingPathComponent("s2.png"), r: 0.7, g: 0.3, b: 0.7)

        // 未配置 AI（disabled）时：第一张走本地 OCR 唯一命中，第二张平稳进入待复核（零网络请求）
        let noAITransport = ScriptedInboxAITransport(handlers: [])
        let firstOCRFlag = SleepRecorder()
        let noAIEngine = PhotoInboxMatcherEngine(
            service: service,
            aiClient: AIClient(transport: noAITransport),
            sleepAction: { _ in },
            ocrProvider: { _ in
                if firstOCRFlag.delays.isEmpty {
                    firstOCRFlag.record(1)
                    return ["Martin de Candre", "Savon", "Absinthe"]
                }
                return []
            }
        )
        _ = noAIEngine.scanInbox()
        var disabledAI = AIConfig()
        disabledAI.enabled = false
        noAIEngine.startRecognition(allGearItems: allGear, photoAttachments: nil, aiConfig: disabledAI)
        await noAIEngine.waitUntilIdle()

        XCTAssertEqual(noAITransport.callCount, 0)
        XCTAssertEqual(noAIEngine.state.items.filter { $0.status == .needsReview }.count, 2)
        XCTAssertEqual(noAIEngine.state.items[0].suggestion?.source, .localOCR)
        XCTAssertEqual(noAIEngine.state.items[0].suggestion?.target?.model, "Absinthe")
        XCTAssertNil(noAIEngine.state.items[1].suggestion?.target)

        // 超时重试上限：单图连续超时 maxTimeoutRetries+1 次后应终止并标记 `.failed`
        let dir2 = try tempDir("wsj-p2c-cap-")
        let service2 = PhotoInboxService(dataDirectoryURL: dir2, photoStorage: PhotoStorageService(dataDirectory: dir2, cacheDirectory: try tempDir()))
        try service2.ensureInboxDirectoryExists()
        _ = try writePNG(to: service2.inboxDirectoryURL.appendingPathComponent("timeout.png"), r: 0.5, g: 0.5, b: 0.5)

        let timeoutTransport = ScriptedInboxAITransport(handlers: [
            { _ in throw URLError(.timedOut) },
            { _ in throw URLError(.timedOut) },
            { _ in throw URLError(.timedOut) }
        ])
        let capEngine = PhotoInboxMatcherEngine(
            service: service2,
            aiClient: AIClient(transport: timeoutTransport),
            maxTimeoutRetries: 2,
            sleepAction: { _ in },
            ocrProvider: { _ in [] }
        )
        _ = capEngine.scanInbox()
        capEngine.startRecognition(allGearItems: allGear, photoAttachments: nil, aiConfig: readyAIConfig())
        await capEngine.waitUntilIdle()

        XCTAssertEqual(timeoutTransport.callCount, 3)
        XCTAssertEqual(capEngine.state.items.first?.status, .failed)
    }
}
