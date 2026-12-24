import XCTest

@testable import WetShaveJournal

final class PersonalJournalTests: XCTestCase {
    private func entry(_ date: String, _ process: String = "") -> JournalEntry {
        JournalEntry(
            id: date, date: date,
            fields: [
                JournalField(label: "剃须刀", value: "Alpha"),
                JournalField(label: "过程", value: process),
            ])
    }

    func testIndependentHalfStarsRoundTripAndUndo() throws {
        let key = "剃须刀|alpha"
        let old = GearOverride(brand: "Example", name: "Alpha")
        let db = JournalDatabase(overrides: [key: old])
        var ratings = GearRatings()
        ratings[.overall] = 9
        ratings[.aggression] = 3
        ratings[.efficiency] = 10
        var edited = old
        edited.ratings = ratings
        XCTAssertNotEqual(old.fingerprint, edited.fingerprint)
        let updated = GearMutationService.planUpdateGearItem(
            rawKeys: [key], category: .razor, newOverride: edited, in: db
        ).database
        let loaded = try JSONDecoder().decode(JournalDatabase.self, from: JSONEncoder().encode(updated))
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .razor, in: loaded).first)
        XCTAssertEqual(item.ratings?[.overall], 9)
        XCTAssertEqual(item.ratings?[.aggression], 3)
        XCTAssertEqual(GearOverride.from(item: item).ratings, ratings)
        XCTAssertNil(GearMutationService.planUndoLastOverrideChange(in: loaded).database.overrides[key]?.ratings)
    }

    func testPresentationOnlyAddsDifferingSpecsWhenNeeded() throws {
        let first = GearOverride(brand: "Test", name: "One", material: "Ti")
        let second = GearOverride(brand: "Test", name: "One", material: "Steel")
        var db = JournalDatabase(overrides: ["剃须刀|ti": first])
        let single = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let item = try XCTUnwrap(single.items(for: .razor).first)
        XCTAssertEqual(single.modelLabel(for: item), "One")
        db.overrides["剃须刀|steel"] = second
        let multiple = GearCatalogService.buildSnapshot(from: db, revision: 2)
        XCTAssertEqual(multiple.modelLabel(for: item), "One · Ti")
        XCTAssertEqual(multiple.modelLabel(for: item, showingSpecs: true), "One")
        XCTAssertEqual(multiple.librarySpecTags(for: item).first, "Ti")
        XCTAssertEqual(db.overrides["剃须刀|ti"]?.name, "One")
    }

    func testBrandLineRequiresDistinctText() {
        XCTAssertNil(GearCardText.brandLabel(brand: "Fizz", model: "Fizz"))
        XCTAssertNil(GearCardText.brandLabel(brand: "Mongoose", model: "mongoose II"))
        XCTAssertEqual(GearCardText.brandLabel(brand: "Shavemac", model: "2-Band Silvertip"), "Shavemac")
        XCTAssertEqual(GearCardText.brandLabel(brand: "AC", model: "Acqua"), "AC")
    }

    func testBrushCardShowsHandleSizeShapeAndGradeOnce() throws {
        let brush = GearOverride(
            brand: "Shavemac", name: "Shavemac 2-Band Silvertip", model: "2-Band Silvertip",
            handleBrand: "Rudy Vey", brushMaterial: .badger, badgerTreatment: .gelTip,
            badgerBand: .twoBand, knotSize: "22mm", knotShape: .bulb)
        var other = brush
        other.handleBrand = "Another"
        other.knotSize = "26mm"
        other.knotShape = .fan
        let db = JournalDatabase(overrides: ["剃须刷|rv": brush, "剃须刷|other": other])
        let catalog = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let brushes = catalog.items(for: .brush)
        XCTAssertEqual(brushes.count, 2)
        let item = try XCTUnwrap(brushes.first { $0.knotSize == "22mm" })
        XCTAssertEqual(catalog.modelLabel(for: item, showingSpecs: true), "2-Band Silvertip")
        XCTAssertEqual(catalog.modelLabel(for: item), "2-Band Silvertip · 22mm · Rudy Vey · Bulb")
        XCTAssertEqual(item.handleBrand, "Rudy Vey")
        let tags = [BrushMaterial.badger.displayName, BadgerTreatment.gelTip.displayName, "Bulb"]
        XCTAssertEqual(GearSpecFormatter.specTags(category: .brush, override: brush, onCard: true), tags)
        XCTAssertEqual(GearSpecFormatter.specTags(for: item, onCard: true), tags)
        XCTAssertEqual(catalog.librarySpecTags(for: item).first, "Bulb")
        XCTAssertTrue(GearSpecFormatter.specTags(for: item).contains(BadgerBand.twoBand.displayName))
        XCTAssertEqual(db.overrides["剃须刷|rv"], brush)
    }

    func testBrushBandOnlyHiddenForMatchingGrade() {
        for model in ["2-Band Silvertip", "QUAD 2band", "Two‑Band", "二段獾毛"] {
            XCTAssertTrue(BadgerBand.twoBand.isNamed(in: model), model)
        }
        XCTAssertTrue(BadgerBand.threeBand.isNamed(in: "3 Band D01"))
        for model in ["D02", "12-band", "2 Bandit", "3-Band Silvertip", "二选脊背毛"] {
            XCTAssertFalse(BadgerBand.twoBand.isNamed(in: model), model)
        }
        let brush = GearOverride(brand: "Example", name: "Kuenlun", brushMaterial: .badger, badgerBand: .twoBand)
        XCTAssertTrue(GearSpecFormatter.specTags(category: .brush, override: brush, onCard: true)
            .contains(BadgerBand.twoBand.displayName))
    }

    func testSampleCardKeepsDifferentBaseAndShowsSampleOnlyInBadge() throws {
        let sample = GearOverride(brand: "Test", name: "Sea", soapBase: "V1", isSample: true)
        let full = GearOverride(brand: "Test", name: "Sea", soapBase: "V2")
        let db = JournalDatabase(overrides: ["剃须皂|sample": sample, "剃须皂|full": full])
        let catalog = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let item = try XCTUnwrap(catalog.items(for: .soap).first { $0.isSample })
        XCTAssertEqual(catalog.modelLabel(for: item, showingSpecs: true), "Sea · V1")
        let sampleName = L10n.t("小样", "Sample")
        XCTAssertTrue(catalog.modelLabel(for: item).contains(sampleName))
        XCTAssertEqual(GearSpecFormatter.specTags(category: .soap, override: sample, includeSampleTag: true, onCard: true), [sampleName])
    }

    func testMonthlyComparisonAcrossYearAndLifetimeFrequency() throws {
        let today = try XCTUnwrap(JournalDateFormatter.isoDay.date(from: "2026-01-10"))
        let dates = ["2026-01-09", "2026-01-01", "2025-12-11"]
        let db = JournalDatabase(
            entries: dates.map { entry($0) },
            overrides: [
                "剃须刀|alpha": GearOverride(brand: "Example", name: "Alpha", status: .sold)
            ])
        let catalog = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let report = GearUsageReport(catalog: catalog, category: .razor, month: "2026-01", today: today)
        let row = try XCTUnwrap(report.monthly.first)
        XCTAssertEqual(row.monthCount, 2)
        XCTAssertEqual(row.change, 1)
        XCTAssertFalse(row.firstMonth)
        XCTAssertEqual(try XCTUnwrap(report.frequency.first).daysPerUse, 10, accuracy: 0.01)
        XCTAssertEqual(row.item.status, .sold)
    }

    func testBackfillDoesNotInheritFutureNotesOrDialSettings() throws {
        let entries = [entry("2026-01-09", "顺无痛BBS"), entry("2026-01-03", "3顺2逆微痛DFS 私人备注")]
        let date = try XCTUnwrap(JournalDateFormatter.isoDay.date(from: "2026-01-04"))
        let defaults = try XCTUnwrap(JournalDefaults(entries: entries, on: date))
        XCTAssertEqual(defaults.process.result, .dfs)
        XCTAssertEqual(defaults.process.irritation, .mild)
        XCTAssertEqual(defaults.process.note, "")
        XCTAssertEqual(defaults.process.passes.map(\.setting), ["", ""])
    }

    func testRetryRespectsBudgetAndProviderHints() {
        XCTAssertNil(MetadataRetry.delay(for: .httpError(statusCode: 401, message: "")))
        XCTAssertNil(MetadataRetry.delay(for: .httpError(statusCode: 429, message: "", retryAfterSeconds: 300)))
        XCTAssertEqual(MetadataRetry.delay(for: .httpError(statusCode: 429, message: "", retryAfterSeconds: 7)), 7)
        XCTAssertEqual(MetadataRetry.delay(for: .transportError(code: NSURLErrorTimedOut, message: "")), 2)
        XCTAssertNil(MetadataRetry.delay(for: .cancelled))
    }

    func testSoapLabelsKeepUnknownAndAmbiguousValuesUnclassified() {
        XCTAssertEqual(SoapBaseDisplay.shortName("Ultra Premium CK-6 Formula"), "CK-6")
        XCTAssertEqual(SoapBaseDisplay.shortName("Custom 2.5"), "Custom 2.5")
        XCTAssertEqual(ScentEstimate.family(notes: "雪松、檀香、柠檬"), "木质调")
        XCTAssertNil(ScentEstimate.family(notes: "玫瑰、雪松"))
        XCTAssertNil(ScentEstimate.family(notes: ""))
    }

    func testMultipleCitedVersionsRequireOneExplicitChoice() throws {
        let db = JournalDatabase(overrides: ["剃须皂|forest": GearOverride(brand: "Example", name: "Forest")])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
        let target = try XCTUnwrap(GearMetadataTarget(item: item, in: db, requesting: [.soapBase]))
        let json = #"""
            {"items":[{"id":0,"name":"Forest","suggestions":[
             {"field":"soapBase","terms":[{"original":"V1","value":"V1"}],"versionHint":"Blue",
              "sources":[{"url":"https://example.com/forest","excerpt":"Forest V1 Blue","supports":true}]},
             {"field":"soapBase","terms":[{"original":"V2","value":"V2"}],"versionHint":"Red",
              "sources":[{"url":"https://example.com/forest","excerpt":"Forest V2 Red","supports":true}]}
            ]}]}
            """#
        let response = try JSONDecoder().decode(GearMetadataResponse.self, from: Data(json.utf8))
        let result = AIChatCompletionResult(
            content: json, actualModel: "test", webSearchEvidence: .verifiedWithSources,
            citationURLs: [try XCTUnwrap(URL(string: "https://example.com/forest"))])
        let proposals = response.items[0].proposals(for: target, fields: ["soapBase"], completion: result)
        XCTAssertEqual(Set(proposals.map(\.id)).count, 2)
        XCTAssertFalse(proposals.contains(where: \.canAutoApply))
        XCTAssertEqual(GearMutationService.planMetadataFill(proposals, in: db).applied, 0)
        let selected = try XCTUnwrap(proposals.last)
        let saved = GearMutationService.planMetadataFill([selected], in: db)
        XCTAssertEqual(saved.database.overrides["剃须皂|forest"]?.soapBase, "V2")
        XCTAssertNil(GearMetadataTarget(item: item, in: saved.database, requesting: [.soapBase]))
    }
}

extension PersonalJournalTests {
    @MainActor
    func testBackgroundJobPersistsOnlyTrustedFieldsWithoutDuplicateRequests() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = JournalStore(dataDirectoryURL: dir, loadUserPreferences: false)
        let key = "剃须皂|forest"
        try store.updateGearItem(
            rawKeys: [key], category: .soap,
            newOverride: GearOverride(brand: "Example", name: "Forest", model: "Forest")
        ).get()
        let item = try XCTUnwrap(store.gearItems(for: .soap).first)
        let target = try XCTUnwrap(GearMetadataTarget(item: item, in: store.database, requesting: [.soapBase]))
        store.aiConfig = AIConfig(
            enabled: true, preset: .custom, baseURL: "https://example.invalid/v1",
            model: "gemini-2.5-pro", apiKey: "test", enableWebSearch: false, enableGoogleSearch: true)
        let response = #"""
            {"items":[{"id":0,"name":"Forest","suggestions":[
              {"field":"soapBase","terms":[{"original":"V1","value":"V1"}],
               "sources":[{"url":"https://example.com/forest","excerpt":"Forest V1","supports":true}]}
            ]}]}
            """#
        let data = try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["content": response]]],
            "search_results": [["url": "https://example.com/forest"]],
        ])
        let transport = MockAITransport(handlers: [
            { request in
                let url = try XCTUnwrap(request.url)
                return (
                    data,
                    try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                )
            }
        ])
        let service = WebGearRecognizer(transport: transport)
        let batch = store.metadataBatch
        batch.start([target], store: store, recognizer: service)
        batch.start([target], store: store, recognizer: service)
        await batch.waitForCompletion()
        XCTAssertEqual(transport.requestCount, 1)
        XCTAssertEqual(batch.report?.applied, 1)
        XCTAssertEqual(try store.repository.load()?.overrides[key]?.soapBase, "V1")
        try store.undoLastOverrideChange().get()
        XCTAssertNil(store.database.overrides[key]?.soapBase)
    }
}
