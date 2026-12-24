import XCTest
import AppKit
@testable import WetShaveJournal

final class MockAITransport: AIClientTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [(URLRequest) async throws -> (Data, HTTPURLResponse)]
    private(set) var recordedRequests: [URLRequest] = []

    init(handlers: [(URLRequest) async throws -> (Data, HTTPURLResponse)]) {
        self.handlers = handlers
    }

    private func nextHandler(for request: URLRequest) -> (URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        defer { lock.unlock() }
        recordedRequests.append(request)
        return handlers.isEmpty
            ? { _ in throw URLError(.badServerResponse) }
            : handlers.removeFirst()
    }

    func data(for request: URLRequest, timeout: TimeInterval, resourceTimeout: TimeInterval) async throws -> (Data, URLResponse) {
        let handler = nextHandler(for: request)
        return try await handler(request)
    }

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests.count
    }
}

final class AIServiceTests: XCTestCase {

    private func makeConfig(googleSearch: Bool = true, deepSeek: Bool = false) -> AIConfig {
        AIConfig(
            enabled: true,
            preset: deepSeek ? .deepseek : .custom,
            baseURL: deepSeek ? "https://api.deepseek.com/v1" : "http://127.0.0.1:8317/v1",
            model: deepSeek ? "deepseek-flash" : "gemini-2.5-pro",
            apiKey: "sk-unit-test-secret-key",
            enableWebSearch: deepSeek,
            enableGoogleSearch: googleSearch
        )
    }

    private func httpResp(_ code: Int, url: URL = URL(string: "http://127.0.0.1:8317/v1/chat/completions")!) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
    }

    func testS07GoogleSearchDowngradesOn400AndDoesNotBlindlyRetry401Or429Or500() async throws {
        // 1. HTTP 400 -> 去掉 google_search tools 降级重试 1 次成功
        let downgradeTransport = MockAITransport(handlers: [
            { req in
                let bodyStr = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                XCTAssertTrue(bodyStr.contains("google_search"))
                return (Data(#"{"error":{"message":"unsupported tool google_search"}}"#.utf8), self.httpResp(400))
            },
            { req in
                let bodyStr = String(data: req.httpBody ?? Data(), encoding: .utf8) ?? ""
                XCTAssertFalse(bodyStr.contains("google_search"))
                let okJSON = #"{"model":"gemini-2.5-pro","choices":[{"message":{"content":"OK"}}]}"#
                return (Data(okJSON.utf8), self.httpResp(200))
            }
        ])
        let svc1 = WebGearRecognizer(transport: downgradeTransport, enableFreeCommunityFallback: false)
        let res1 = try await svc1.chatCompletion(system: "s", user: "u", config: makeConfig(googleSearch: true), useWebSearch: true)
        XCTAssertEqual(downgradeTransport.requestCount, 2)
        XCTAssertEqual(res1.webSearchEvidence, .downgradedToPlain)

        // 2. HTTP 401 / 429 / 500 绝不盲目重试，且错误消息脱敏 API Key
        for code in [401, 429, 500] {
            let noRetryTransport = MockAITransport(handlers: [
                { _ in
                    let errJSON = #"{"error":{"message":"invalid auth for sk-unit-test-secret-key"}}"#
                    return (Data(errJSON.utf8), self.httpResp(code))
                }
            ])
            let svc = WebGearRecognizer(transport: noRetryTransport, enableFreeCommunityFallback: false)
            do {
                _ = try await svc.chatCompletion(system: "s", user: "u", config: makeConfig(deepSeek: true), useWebSearch: true)
                XCTFail("Expected HTTP \(code) to throw")
            } catch {
                XCTAssertEqual(noRetryTransport.requestCount, 1, "HTTP \(code) must NOT retry")
                XCTAssertFalse(error.localizedDescription.contains("sk-unit-test-secret-key"))
            }
        }
    }

    func testS07DistinguishesToolAcceptedVsVerifiedGrounding() async throws {
        // 无 groundingMetadata / citations -> toolAcceptedUnverified
        let unverifiedTransport = MockAITransport(handlers: [
            { _ in
                let json = #"{"model":"gemini-2.5-pro","choices":[{"message":{"content":"OK"}}]}"#
                return (Data(json.utf8), self.httpResp(200))
            }
        ])
        let svc1 = WebGearRecognizer(transport: unverifiedTransport, enableFreeCommunityFallback: false)
        let r1 = try await svc1.chatCompletion(system: "s", user: "u", config: makeConfig(googleSearch: true), useWebSearch: true)
        XCTAssertEqual(r1.webSearchEvidence, .toolAcceptedUnverified)

        // 含 citations -> verifiedWithSources
        let verifiedTransport = MockAITransport(handlers: [
            { _ in
                let json = #"{"model":"gemini-2.5-pro","citations":["https://blacklandrazors.com"],"choices":[{"message":{"content":"OK"}}]}"#
                return (Data(json.utf8), self.httpResp(200))
            }
        ])
        let svc2 = WebGearRecognizer(transport: verifiedTransport, enableFreeCommunityFallback: false)
        let r2 = try await svc2.chatCompletion(system: "s", user: "u", config: makeConfig(googleSearch: true), useWebSearch: true)
        XCTAssertEqual(r2.webSearchEvidence, .verifiedWithSources)
    }

    func testS08AuditRejectsOmittedUnknownDuplicateIDsAndProtectsManualItems() async throws {
        func makeItem(_ id: String, name: String, manual: Bool = false) -> GearItem {
            GearItem(
                id: id,
                category: .razor,
                canonicalKey: id,
                brand: "Blackland",
                name: name,
                model: name,
                count: 5,
                lastUsedDate: "2026-04-01",
                rawKeys: [id],
                isPending: false,
                razorType: .de,
                isAdjustable: false,
                isSlant: false,
                material: manual ? "钛合金" : (id == "r1" ? "黄铜" : nil),
                plateType: nil,
                gapOrSpec: nil,
                bladeType: nil,
                handleBrand: nil,
                brushMaterial: nil,
                badgerTreatment: nil,
                badgerBand: nil,
                knotSize: nil,
                knotShape: nil,
                isSample: false,
                status: .active,
                notes: nil,
                recognizedSource: nil,
                isManuallyConfirmed: manual
            )
        }

        let items = [
            makeItem("r1", name: "Blackbird"),          // unchanged
            makeItem("r2", name: "Blackbird Manual", manual: true), // manual protected + low confidence
            makeItem("r3", name: "Unknown Spec"),       // undetermined
            makeItem("r4", name: "Omitted By AI"),      // omitted -> MUST be failed, never verified!
            makeItem("r5", name: "Duplicated By AI")    // returned in both checkedIds & updates -> rejected!
        ]

        let auditReplyContent = """
        {
          "checkedIds": ["r1", "r5", "invented-id-999"],
          "undeterminedIds": ["r3"],
          "updates": [
            {
              "id": "r2",
              "brand": "Blackland",
              "name": "Blackbird Changed",
              "material": "不锈钢",
              "plateType": "SB",
              "confidence": 0.65,
              "reason": "fill missing plate"
            },
            {
              "id": "r5",
              "brand": "Blackland",
              "material": "不锈钢",
              "confidence": 0.9,
              "reason": "duplicate status conflict"
            }
          ],
          "merges": [{"sourceId":"r1","targetId":"r2","reason":"similar name"}]
        }
        """

        let escapedContent = String(data: try JSONEncoder().encode(auditReplyContent), encoding: .utf8)!
        let envelope = #"{"model":"gemini-2.5-pro","choices":[{"message":{"content":\#(escapedContent)}}]}"#

        let transport = MockAITransport(handlers: [
            { _ in (Data(envelope.utf8), self.httpResp(200)) }
        ])
        let svc = WebGearRecognizer(transport: transport, enableFreeCommunityFallback: false)
        let report = try await svc.auditGearItems(items: items, aiConfig: makeConfig(googleSearch: false))

        XCTAssertEqual(report.details.first(where: { $0.kind == .undetermined })?.item.id, "r3")
        let conflict = try XCTUnwrap(report.details.first(where: { $0.kind == .mergeConflict }))
        XCTAssertEqual(conflict.item.id, "r1")
        XCTAssertEqual(conflict.target?.id, "r2")
        XCTAssertFalse(conflict.reason.isEmpty)
        XCTAssertEqual(report.skippedCount, 1)
        XCTAssertEqual(report.plannedCount, 5)
        // 仅 r1 (unchanged) + r2 (suggestedUpdate) 计入 verifiedCount
        XCTAssertEqual(report.verifiedCount, 2)
        XCTAssertEqual(report.itemStatuses["r1"], .unchanged)
        XCTAssertEqual(report.itemStatuses["r2"], .suggestedUpdate)
        XCTAssertEqual(report.itemStatuses["r3"], .undetermined)
        XCTAssertEqual(report.itemStatuses["r4"], .failed)
        XCTAssertEqual(report.itemStatuses["r5"], .failed)

        XCTAssertEqual(report.undeterminedItems.map(\.id), ["r3"])
        XCTAssertEqual(Set(report.failedItems.map(\.id)), Set(["r4", "r5"]))
        XCTAssertGreaterThanOrEqual(report.unknownOrDuplicateIDCount, 2) // invented-id-999 + r5 dup

        // r2 已人工确认：原有材质「钛合金」不可被覆盖为「不锈钢」，仅补全空白底板「SB」，且默认不勾选
        let r2Proposal = try XCTUnwrap(report.updates.first(where: { $0.item.id == "r2" }))
        XCTAssertEqual(r2Proposal.proposed.material, "钛合金")
        XCTAssertEqual(r2Proposal.proposed.plateType, .sb)
        XCTAssertFalse(r2Proposal.selected)
    }

    func testS08AuditHandlesCorruptJSONAsFailureNotSilentSuccess() async throws {
        let item = GearItem(
            id: "r1", category: .razor, canonicalKey: "r1", brand: "Karve", name: "CB", model: "CB",
            count: 1, lastUsedDate: "2026-04-01", rawKeys: ["r1"], isPending: false,
            razorType: .de, isAdjustable: false, isSlant: false, material: nil, plateType: nil,
            gapOrSpec: nil, bladeType: nil, handleBrand: nil, brushMaterial: nil, badgerTreatment: nil,
            badgerBand: nil, knotSize: nil, knotShape: nil, isSample: false, status: .active,
            notes: nil, recognizedSource: nil
        )
        let envelope = #"{"model":"gemini-2.5-pro","choices":[{"message":{"content":"not json at all"}}]}"#
        let transport = MockAITransport(handlers: [
            { _ in (Data(envelope.utf8), self.httpResp(200)) }
        ])
        let svc = WebGearRecognizer(transport: transport, enableFreeCommunityFallback: false)
        let report = try await svc.auditGearItems(items: [item], aiConfig: makeConfig(googleSearch: false))

        XCTAssertEqual(report.verifiedCount, 0)
        XCTAssertEqual(report.failedItems.count, 1)
        XCTAssertEqual(report.failures.count, 1)
    }

    func testSharedVisionRequestAndUnsupportedErrorForLogoReview() async throws {
        let dataURL = "data:image/jpeg;base64,YQ=="
        let transport = MockAITransport(handlers: [
            { req in
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
                let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
                let userContent = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
                XCTAssertEqual(userContent.map { $0["type"] as? String }, ["text", "image_url"])
                let image = try XCTUnwrap(userContent.last?["image_url"] as? [String: Any])
                XCTAssertEqual(image["url"] as? String, dataURL)
                return (Data(#"{"choices":[{"message":{"content":"OK"}}]}"#.utf8), self.httpResp(200))
            },
            { _ in
                let error = #"{"error":{"message":"unknown variant `image_url`, expected string content"}}"#
                return (Data(error.utf8), self.httpResp(400))
            }
        ])
        let client = AIClient(transport: transport)
        let config = makeConfig(googleSearch: false)
        let result = try await client.chatCompletion(system: "Review logo", user: "Candidate", imageDataURL: dataURL, config: config)
        XCTAssertEqual(result.content, "OK")
        do {
            _ = try await client.chatCompletion(system: "Review logo", user: "Candidate", imageDataURL: dataURL, config: config)
            XCTFail("Expected visionNotSupported")
        } catch let error as AIClientError {
            guard case .visionNotSupported = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testMetadataEvidenceGatesDefaultSelectionAndExcludesUnsupportedNotes() async throws {
        let rule = GearOverride(brand: "Example", name: "Example Forest V2", model: "Forest V2")
        let db = JournalDatabase(overrides: ["剃须皂|exampleforestv2": rule])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
        let target = try XCTUnwrap(GearMetadataTarget(
            item: item, in: db, requesting: [.soapBase, .scentNotes, .soapFormula, .ingredients]
        ))
        let content = #"""
        {"items":[{"id":0,"name":"Example Forest V2","suggestions":[
        {"field":"soapBase","terms":[{"original":"Forest Base V2","value":"Forest Base V2"}],
         "sources":[{"url":"https://example.com/forest","excerpt":"Forest Base V2","supports":true}]},
        {"field":"scentNotes","terms":[{"original":"Cedar","value":"雪松"},{"original":"Rose","value":"玫瑰"}],
         "sources":[{"url":"https://www.reddit.com/r/wetshaving/comments/test","excerpt":"Notes of cedar","supports":true}]},
        {"field":"ingredients","terms":[{"original":"shea butter","value":"乳木果油"}],
         "sources":[{"url":"https://example.com/forest","excerpt":"Contains shea butter","supports":true},
                    {"url":"https://damnfineshave.com/thread-test","excerpt":"A different list without shea","supports":false}]},
        {"field":"soapFormula","terms":[{"original":"vegan","value":"素皂"}],
         "sources":[{"url":"https://www.reddit.com/r/wetshaving/comments/test","excerpt":"Forest V2 is labeled vegan","supports":true},
                    {"url":"https://damnfineshave.com/thread-test","excerpt":"The vegan version is Forest V2","supports":true}]}
        ]}]}
        """#
        func response(cited: Bool) throws -> Data {
            var envelope: [String: Any] = ["choices": [["message": ["content": content]]]]
            if cited {
                envelope["search_results"] = [
                    "https://example.com/forest", "https://www.reddit.com/r/wetshaving/comments/test",
                    "https://damnfineshave.com/thread-test"
                ].map { ["url": $0] }
            }
            return try JSONSerialization.data(withJSONObject: envelope)
        }
        let uncited = try response(cited: false)
        let cited = try response(cited: true)
        let transport = MockAITransport(handlers: [
            { _ in (uncited, self.httpResp(200)) },
            { _ in (cited, self.httpResp(200)) },
            { _ in (uncited, self.httpResp(200)) }
        ])
        let service = WebGearRecognizer(transport: transport)
        let relay = try await service.supplementGearMetadata(targets: [target], config: makeConfig()) { _ in }
        XCTAssertTrue(relay.proposals.isEmpty)
        let linked = try await service.supplementGearMetadata(targets: [target], config: makeConfig()) { _ in }
        XCTAssertEqual(Set(linked.proposals.map(\.field)), [.soapBase, .scentNotes, .ingredients, .soapFormula])
        XCTAssertFalse(linked.proposals.contains(where: \.highConfidence), "Citations attest URLs, not model-generated excerpts")
        let notes = try XCTUnwrap(linked.proposals.first { $0.field == .scentNotes })
        XCTAssertEqual(notes.value, "雪松")
        XCTAssertEqual(notes.unsupportedTerms, ["玫瑰"])
        XCTAssertEqual(notes.sourceLinks.count, 1)
        let ingredients = try XCTUnwrap(linked.proposals.first { $0.field == .ingredients })
        XCTAssertFalse(ingredients.highConfidence)
        XCTAssertTrue(ingredients.sourceLinks.contains(where: \.contradicts))
        let plain = try await service.supplementGearMetadata(targets: [target], config: makeConfig(googleSearch: false)) { _ in }
        XCTAssertTrue(plain.proposals.isEmpty)
        XCTAssertTrue(plain.searchWasUnavailable)
        XCTAssertEqual(plain.unavailableFields, 4)
        XCTAssertEqual(transport.requestCount, 2, "Disabled search must not send the equipment list to an AI endpoint")
    }

    func testCredentialCannotFollowProviderPortOrCrossOriginRedirect() async throws {
        let transport = MockAITransport(handlers: [])
        let client = AIClient(transport: transport)
        var config = makeConfig()
        let original = try XCTUnwrap(URL(string: config.baseURL))
        let previous = config.apiKey
        var request = URLRequest(url: original)
        request.setValue("Bearer dummy", forHTTPHeaderField: "Authorization")
        XCTAssertTrue(AIRedirectPolicy.allows(original: request, proposed: URLRequest(url: original.appendingPathComponent("next"))))
        XCTAssertFalse(AIRedirectPolicy.allows(original: request, proposed: URLRequest(url: URL(string: "https://service-b.example/v1")!)))
        XCTAssertFalse(AIRedirectPolicy.allows(original: request, proposed: URLRequest(url: URL(string: "http://127.0.0.1:8320/v1")!)))
        config.baseURL += "/other"
        XCTAssertEqual(config.key(for: original), previous)
        config.baseURL = "http://127.0.0.1:8318/v1"
        XCTAssertNil(config.key(for: original)); XCTAssertTrue(config.apiKey.isEmpty)
        do { _ = try await client.chatCompletion(system: "s", user: "u", config: config); XCTFail("missing key") }
        catch AIClientError.missingAPIKey {}
        config.apiKey = "dummy-other"
        config.preset = .gemini
        XCTAssertTrue(config.apiKey.isEmpty)
        config.baseURL = original.absoluteString
        XCTAssertTrue(config.apiKey.isEmpty, "Switching back must not resurrect a session-only key")
        XCTAssertEqual(transport.requestCount, 0)
    }

    @MainActor
    func testStartupAndSwitchUseNoKeychainUntilExplicitLoad() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "wsj.test.quiet.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        var reads: [AIEndpointOrigin] = []
        let vault = AIKeyVault(read: { origin in
            reads.append(origin)
            return "dummy-saved"
        }, save: { _, _ in XCTFail("No writes") }, remove: { _ in XCTFail("No deletes") })
        let config = AIConfig.load(defaults: defaults, hasLegacyCredential: false)
        XCTAssertTrue(config.config.apiKey.isEmpty)
        XCTAssertNil(config.warning)
        let store = JournalStore(dataDirectoryURL: directory, photoCacheDirectoryURL: directory.appendingPathComponent("cache"),
                                 loadUserPreferences: false, aiKeyVault: vault)
        store.selectAIProvider(.openai)
        store.restoreSessionAIKey()
        XCTAssertTrue(store.canQuitForUpdate)
        XCTAssertTrue(reads.isEmpty)
        let origin = try XCTUnwrap(store.aiConfig.credentialOrigin)
        store.loadAIKeyForEndpoint()
        XCTAssertEqual(reads, [origin])
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-saved")
        store.selectAIProvider(.deepseek)
        XCTAssertTrue(store.aiConfig.apiKey.isEmpty)
        store.selectAIProvider(.openai)
        XCTAssertTrue(store.isAIKeySaved)
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-saved")
        XCTAssertEqual(reads, [origin])
    }

    @MainActor
    func testSavedKeySurvivesReopeningWithoutPuttingItInPreferences() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "wsj.test.retention.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            preferences.removePersistentDomain(forName: suite)
        }
        var items: [AIEndpointOrigin: String] = [:]
        var writes = 0
        let vault = AIKeyVault(read: { items[$0] }, save: { value, origin in
            writes += 1
            items[origin] = value
        }, remove: { _ in XCTFail("Must not delete on update") })
        let store = JournalStore(dataDirectoryURL: directory, photoCacheDirectoryURL: directory.appendingPathComponent("cache"),
                                 loadUserPreferences: false, aiKeyVault: vault)
        store.setAIBaseURL("https://retention.example/v1")
        store.aiConfig.apiKey = "dummy-typed"
        XCTAssertTrue(store.hasUnsavedAIKey)
        XCTAssertFalse(store.canQuitForUpdate)
        XCTAssertEqual(writes, 0)
        let tested = store.aiConfig
        store.saveTestedAIKey(tested, succeeded: false)
        XCTAssertEqual(writes, 0)
        store.saveTestedAIKey(tested, succeeded: true)
        XCTAssertTrue(store.isAIKeySaved)
        XCTAssertTrue(store.canQuitForUpdate)
        store.saveTestedAIKey(tested, succeeded: true)
        XCTAssertEqual(writes, 1)
        store.aiConfig.model = "changed"
        store.setAIBaseURL("https://RETENTION.EXAMPLE:443/v2")
        XCTAssertTrue(store.isAIKeySaved)
        store.aiConfig.saveNonSensitiveToUserDefaults(defaults: preferences)
        let storedSettings = try XCTUnwrap(preferences.persistentDomain(forName: suite))
        XCTAssertFalse(storedSettings.values.contains { $0 as? String == "dummy-typed" })
        let reopened = AIConfig.load(defaults: preferences, hasLegacyCredential: false)
        XCTAssertNil(reopened.warning)
        XCTAssertTrue(reopened.config.apiKey.isEmpty)
        let next = JournalStore(dataDirectoryURL: directory, photoCacheDirectoryURL: directory.appendingPathComponent("cache"),
                                loadUserPreferences: false, aiKeyVault: vault)
        next.aiConfig = reopened.config
        next.restoreSessionAIKey()
        XCTAssertTrue(next.aiConfig.apiKey.isEmpty)
        next.loadAIKeyForEndpoint()
        XCTAssertEqual(next.aiConfig.apiKey, "dummy-typed")
        XCTAssertEqual(writes, 1)
    }

    @MainActor
    func testReadFailureMissingItemAndSaveFailureKeepCurrentInput() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var deny = true
        var saved: String? = nil
        let vault = AIKeyVault(read: { _ in
            if deny { throw KeychainStoreError.osStatus(-128) }
            return saved
        }, save: { _, _ in throw KeychainStoreError.osStatus(-25293) },
                               remove: { _ in XCTFail("A failed save or a discarded edit must not delete anything") })
        let store = JournalStore(dataDirectoryURL: directory, photoCacheDirectoryURL: directory.appendingPathComponent("cache"),
                                 loadUserPreferences: false, aiKeyVault: vault)
        store.aiConfig.apiKey = "dummy-session"
        store.loadAIKeyForEndpoint()
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-session")
        XCTAssertNotNil(store.keychainWarningMessage)
        deny = false
        store.loadAIKeyForEndpoint()
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-session")
        saved = "dummy-prior"
        store.restoreSessionAIKey()
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-session", "Submitting the URL should not overwrite a draft")
        XCTAssertFalse(store.saveAIKeyForEndpoint())
        XCTAssertFalse(store.canQuitForUpdate)
        XCTAssertTrue(store.hasUnsavedAIKey)
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-session")
        store.discardUnsavedAIKey()
        XCTAssertTrue(store.aiConfig.apiKey.isEmpty)
        store.loadAIKeyForEndpoint()
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-prior")
        XCTAssertTrue(store.isAIKeySaved)
        XCTAssertNil(store.keychainWarningMessage)
        deny = true
        store.loadAIKeyForEndpoint()
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-prior")
        XCTAssertNotNil(store.keychainWarningMessage)
        XCTAssertTrue(store.canQuitForUpdate)
    }

    @MainActor
    func testLateConnectionResultCannotSaveAnotherKeyOrAnotherServer() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = AIKeyVault(read: { _ in nil }, save: { _, _ in XCTFail("Stale result") },
                               remove: { _ in XCTFail("No saved items to delete") })
        let store = JournalStore(dataDirectoryURL: directory, photoCacheDirectoryURL: directory.appendingPathComponent("cache"),
                                 loadUserPreferences: false, aiKeyVault: vault)
        store.aiConfig.apiKey = "dummy-first"
        let tested = store.aiConfig
        store.aiConfig.apiKey = "dummy-second"
        store.saveTestedAIKey(tested, succeeded: true)
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-second")
        store.setAIBaseURL("https://another-server.example")
        XCTAssertTrue(store.aiConfig.apiKey.isEmpty)
        store.aiConfig.apiKey = "dummy-first"
        store.saveTestedAIKey(tested, succeeded: true)
        XCTAssertTrue(store.hasUnsavedAIKey)
        store.clearAIAPIKey()
        XCTAssertTrue(store.hasUnsavedAIKey)
    }

    @MainActor
    func testSettingsStoreExplicitSaveLoadAndDeleteStayOnSelectedOrigin() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        var items: [AIEndpointOrigin: String] = [:]
        let vault = AIKeyVault(read: { items[$0] }, save: { key, origin in items[origin] = key },
                               remove: { items.removeValue(forKey: $0) })
        let store = JournalStore(dataDirectoryURL: tmp, photoCacheDirectoryURL: tmp.appendingPathComponent("cache"),
                                 loadUserPreferences: false, aiKeyVault: vault)
        store.aiConfig.apiKey = "dummy-a"
        XCTAssertTrue(items.isEmpty, "Typing is session-only")
        store.saveAIKeyForEndpoint()
        let first = try XCTUnwrap(store.aiConfig.credentialOrigin)
        store.selectAIProvider(.openai)
        let second = try XCTUnwrap(store.aiConfig.credentialOrigin)
        XCTAssertNotEqual(first, second); XCTAssertTrue(store.aiConfig.apiKey.isEmpty)
        store.aiConfig.apiKey = "dummy-b"; store.saveAIKeyForEndpoint()
        store.selectAIProvider(.deepseek)
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-a")
        store.selectAIProvider(.custom); XCTAssertTrue(store.aiConfig.apiKey.isEmpty)
        store.setAIBaseURL("https://API.OPENAI.COM:443/other"); store.restoreSessionAIKey()
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-b")
        store.clearAIAPIKey(); XCTAssertEqual(items, [first: "dummy-a"])
        store.setAIBaseURL("https://api.deepseek.com/v1"); store.restoreSessionAIKey()
        XCTAssertEqual(store.aiConfig.apiKey, "dummy-a")
    }

    func testRecognitionAndSavedAuditCannotPreselectUnverifiedExcerpts() async throws {
        let rule = GearOverride(brand: "Example", name: "Example Forest V2", model: "Forest V2")
        let db = JournalDatabase(overrides: ["剃须皂|exampleforestv2": rule])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
        let suggestion: [String: Any] = ["id": item.id, "name": item.name, "soapBase": "Forest V2",
                                         "soapBaseEvidence": "Contains Forest V2", "confidence": 0.99]
        func envelope(_ body: Any) throws -> Data {
            let content = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
            return try JSONSerialization.data(withJSONObject: ["citations": ["https://example.com/detail"],
                                                                "choices": [["message": ["content": content]]]])
        }
        let recognition = try envelope(suggestion)
        let audit = try envelope(["updates": [suggestion]])
        let transport = MockAITransport(handlers: [{ _ in (recognition, self.httpResp(200)) }, { _ in (audit, self.httpResp(200)) }])
        let service = WebGearRecognizer(transport: transport, enableFreeCommunityFallback: false)
        let quick = await service.recognize(name: item.name, category: .soap, aiConfig: makeConfig())
        XCTAssertNil(quick.soapBase)
        let report = try await service.auditGearItems(items: [item], aiConfig: makeConfig())
        var proposal = try XCTUnwrap(report.updates.first); XCTAssertEqual(proposal.proposed.soapBase, "Forest V2")
        XCTAssertFalse(proposal.selected)
        proposal.selected = true
        var session = AIHealthCheckSession(schemaVersion: 1, savedAt: "", scopeRawValue: "", plannedCount: 1,
                                           verifiedCount: 1, skippedCount: 0, unknownOrDuplicateIDCount: 0, retryRound: 0,
                                           updates: [proposal], merges: [], undeterminedItems: [], failedItems: [], batchFailures: [])
        XCTAssertFalse(try XCTUnwrap(session.updatesForReview.first).selected)
        session.schemaVersion = 2
        XCTAssertTrue(try XCTUnwrap(session.updatesForReview.first).selected, "Keep deliberate choices in v2 sessions")
    }

    func testResearchToolRejectionDoesNotRetryPlainOrContinueRemoteBatches() async throws {
        let rule = GearOverride(brand: "Example", name: "Example Forest V2", model: "Forest V2")
        let db = JournalDatabase(overrides: ["剃须皂|exampleforestv2": rule])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
        let target = try XCTUnwrap(GearMetadataTarget(item: item, in: db, requesting: [.scentNotes]))
        let transport = MockAITransport(handlers: [{ _ in
            (Data(#"{"error":{"message":"unsupported tool google_search"}}"#.utf8), self.httpResp(400))
        }])
        let service = WebGearRecognizer(transport: transport, enableFreeCommunityFallback: false)
        let result = try await service.supplementGearMetadata(targets: Array(repeating: target, count: 5), config: makeConfig()) { _ in }
        XCTAssertTrue(result.searchWasUnavailable); XCTAssertEqual(result.unavailableFields, 5)
        XCTAssertTrue(result.proposals.isEmpty); XCTAssertEqual(transport.requestCount, 1)
        XCTAssertFalse(AIClient.shouldDowngradeWebSearchTool(statusCode: 400, responseData: Data(#"{"error":{"message":"invalid model"}}"#.utf8)))
    }

    func testBrandLogoImageProcessorTrimCircleAndBlankFiltering() throws {
        func makeCanvas(width: Int, height: Int, fill: NSColor, innerRect: NSRect?, innerColor: NSColor?) -> NSImage {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            fill.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            if let r = innerRect, let c = innerColor {
                c.setFill()
                r.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            let png = rep.representation(using: .png, properties: [:])!
            return NSImage(data: png)!
        }

        // 1. 纯白空白图必须被识别并过滤
        let blankWhite = makeCanvas(width: 120, height: 120, fill: .white, innerRect: nil, innerColor: nil)
        XCTAssertTrue(BrandLogoImageProcessor.isBlankOrUniform(blankWhite))

        // 2. 带大白边的宽字标自动去白边并长边缩放到 256px，保持横向比例
        let wideOnWhite = makeCanvas(
            width: 400,
            height: 200,
            fill: .white,
            innerRect: NSRect(x: 100, y: 70, width: 200, height: 60),
            innerColor: .systemBlue
        )
        XCTAssertFalse(BrandLogoImageProcessor.isBlankOrUniform(wideOnWhite))
        let normalized = try XCTUnwrap(BrandLogoImageProcessor.normalizeLogo(wideOnWhite, trimMode: .auto, maxLongEdge: 256))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: normalized.pngData))
        XCTAssertEqual(rep.pixelsWide, 256)
        XCTAssertLessThan(rep.pixelsHigh, 120) // 去掉上下白边后明显更紧凑

        // 3. 圆形裁切输出 256×256 且四角完全透明
        let squareLogo = makeCanvas(
            width: 180,
            height: 180,
            fill: .black,
            innerRect: NSRect(x: 30, y: 30, width: 120, height: 120),
            innerColor: .systemYellow
        )
        let circular = try XCTUnwrap(BrandLogoImageProcessor.normalizeLogo(squareLogo, trimMode: .none, circularMask: true, maxLongEdge: 256))
        let cRep = try XCTUnwrap(NSBitmapImageRep(data: circular.pngData))
        XCTAssertEqual(cRep.pixelsWide, 256)
        XCTAssertEqual(cRep.pixelsHigh, 256)
        let cornerAlpha = cRep.colorAt(x: 2, y: 2)?.alphaComponent ?? 1.0
        XCTAssertLessThan(cornerAlpha, 0.05)
    }

    func testAILogoFinderSSRFHeaderExtractionWaybackAndVisionPipeline() async throws {
        // 1. SSRF 私有网段与非法协议严格拦截，同时放行品牌官网及 Shopify 图片 CDN
        XCTAssertFalse(AILogoFinderService.isSafePublicURL(URL(string: "http://127.0.0.1:8080/logo.png")!, allowImageCDN: true))
        XCTAssertFalse(AILogoFinderService.isSafePublicURL(URL(string: "http://192.168.1.5/logo.png")!, allowImageCDN: true))
        XCTAssertFalse(AILogoFinderService.isSafePublicURL(URL(string: "http://169.254.169.254/latest/meta-data")!, allowImageCDN: true))
        XCTAssertFalse(AILogoFinderService.isSafePublicURL(URL(string: "file:///etc/passwd")!, allowImageCDN: true))
        XCTAssertFalse(AILogoFinderService.isSafePublicURL(URL(string: "https://www.etsy.com/shop/test")!, allowImageCDN: true))
        XCTAssertTrue(AILogoFinderService.isSafePublicURL(URL(string: "https://cdn.shopify.com/s/files/logo.png")!, allowImageCDN: true))
        XCTAssertTrue(AILogoFinderService.isSafePublicURL(URL(string: "https://ethosgroomingessentials.com/")!, allowImageCDN: false))

        // 2. HTML 页头智能提取：优先 <header> logo，跳过国旗与 .svg
        let sampleHTML = """
        <html><head>
        <link rel="icon" href="/favicon.svg">
        <meta property="og:image" content="https://examplebrand.com/og.png">
        </head><body>
        <header>
          <img src="//cdn.shopify.com/static/images/flags/ca.svg?format=jpg" class="country-flag">
          <img class="site-header__logo-image" src="//examplebrand.com/cdn/shop/files/brand-logo.png">
        </header>
        </body></html>
        """
        let extracted = AILogoFinderService.extractSmartHTMLCandidates(
            html: sampleHTML,
            baseURL: URL(string: "https://examplebrand.com/")!
        )
        XCTAssertEqual(extracted.first?.url, "https://examplebrand.com/cdn/shop/files/brand-logo.png")
        XCTAssertEqual(extracted.first?.source, .officialHeader)
        XCTAssertFalse(extracted.contains { $0.url.contains("flags/") || $0.url.hasSuffix(".svg") })

        // 3. 端到端 Mock：AI 发现官网 → 官网返回 402 → 自动走 Wayback 归档页提取页头标 → AI 视觉核验通过
        let samplePNG: Data = {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 120,
                pixelsHigh: 60,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.clear.setFill()
            NSRect(x: 0, y: 0, width: 120, height: 60).fill()
            NSColor.systemRed.setFill()
            NSRect(x: 15, y: 12, width: 90, height: 36).fill()
            NSGraphicsContext.restoreGraphicsState()
            return rep.representation(using: .png, properties: [:])!
        }()

        struct MockLogoHTTPFetcher: AILogoHTTPFetcher {
            let png: Data
            func fetch(url: URL) async -> (Data, HTTPURLResponse)? {
                let s = url.absoluteString
                func resp(_ code: Int, ct: String = "text/html") -> HTTPURLResponse {
                    HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": ct])!
                }
                if s == "https://archivedbrand.com" || s == "https://archivedbrand.com/" {
                    return (Data("Payment Required".utf8), resp(402))
                }
                if s.contains("archive.org/wayback/available") {
                    let wbJSON = #"{"archived_snapshots":{"closest":{"url":"https://web.archive.org/web/20250101/https://archivedbrand.com/"}}}"#
                    return (Data(wbJSON.utf8), resp(200, ct: "application/json"))
                }
                if s == "https://web.archive.org/web/20250101/https://archivedbrand.com/" {
                    let wbHTML = #"<header><img class="logo__img" src="https://web.archive.org/web/20250101im_/https://archivedbrand.com/logo.png"></header>"#
                    return (Data(wbHTML.utf8), resp(200))
                }
                if s.contains("archivedbrand.com/logo.png") {
                    return (png, resp(200, ct: "image/png"))
                }
                return nil
            }
        }

        let aiTransport = MockAITransport(handlers: [
            { _ in
                let discovery = #"{"canonicalName":"Archived Brand","officialSiteURL":"https://archivedbrand.com/","directLogoURLs":[],"reasoning":"Found official site"}"#
                let env: [String: Any] = ["model": "gemini-2.5-pro", "choices": [["message": ["content": discovery]]]]
                return (try JSONSerialization.data(withJSONObject: env), self.httpResp(200))
            },
            { _ in
                let audit = #"{"selectedIndex":0,"isAuthentic":true,"isCircularEmblem":false,"cropRect":null,"reason":"Verified official transparent wordmark"}"#
                let env: [String: Any] = ["model": "gemini-2.5-pro", "choices": [["message": ["content": audit]]]]
                return (try JSONSerialization.data(withJSONObject: env), self.httpResp(200))
            }
        ])

        let finder = AILogoFinderService(aiTransport: aiTransport, httpFetcher: MockLogoHTTPFetcher(png: samplePNG))
        let result = await finder.findLogoCandidates(for: "Archived Brand", category: .soap, aiConfig: makeConfig(googleSearch: true))

        XCTAssertTrue(result.visionVerified)
        XCTAssertEqual(result.candidates.count, 1)
        XCTAssertEqual(result.candidates.first?.source, .waybackHeader)
        XCTAssertEqual(result.candidates.first?.aiRecommended, true)
        XCTAssertEqual(result.candidates.first?.pixelWidth, 256)
        XCTAssertEqual(result.recommendedCandidateID, result.candidates.first?.id)
    }
}
