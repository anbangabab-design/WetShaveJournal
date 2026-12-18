import XCTest
@testable import WetShaveJournal

private actor ReferenceRequests {
    var urls: [URL] = []
    func add(_ url: URL) { urls.append(url) }
}

private let wsdbMap = Data("""
    <urlset>
      <url><loc>https://wsdb.pages.dev/software/maker-cedar-soap/</loc></url>
      <url><loc>https://wetshavingdatabase.com/software/maker-cedar-aftershave/</loc></url>
      <url><loc>https://wetshavingdatabase.com/software/maker-cedar-reserve-soap/</loc></url>
      <url><loc>https://other.invalid/software/maker-cedar-soap/</loc></url>
    </urlset>
    """.utf8)
private let wsdbPage = Data("""
    <script type="application/ld+json">{"@type":"Product","name":"Maker - Cedar",
    "brand":{"name":"Maker"},"category":"Soap",
    "additionalProperty":[{"name":"Scent Notes","value":"Cedar, Lavender"}]}</script>
    <div class="ing-body"><p style="white-space:pre-wrap;">Water, Beef Tallow, Shea Butter</p></div>
    """.utf8)

final class GearReferenceTests: XCTestCase {
    private func target(_ category: GearCategory = .soap, name: String = "Cedar", base: String? = nil,
                        attributes: GearProductAttributes? = nil) throws -> GearMetadataTarget {
        let rule = GearOverride(brand: "Maker", name: name, model: name, soapBase: base, productAttributes: attributes)
        let db = JournalDatabase(overrides: [category.rawValue + "|test": rule])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: category, in: db).first)
        return try XCTUnwrap(GearMetadataTarget(item: item, in: db, requesting: Set(GearMetadataField.allCases)))
    }

    private func page(_ category: String, name: String = "Cedar", maker: String = "Maker",
                      fields: [String: String]) throws -> ReferenceProduct {
        let product: [String: Any] = ["@type": "Thing", "additionalType": "https://schema.org/Product",
            "name": name, "category": category, "brand": ["name": maker],
            "additionalProperty": fields.map { ["name": $0.key, "value": $0.value] }]
        let json = try JSONSerialization.data(withJSONObject: ["@type": "WebPage", "mainEntity": product])
        let html = "<script type='application/ld+json'>\(String(decoding: json, as: UTF8.self))</script>"
        return try ReferenceProduct(data: Data(html.utf8), url: XCTUnwrap(URL(string: "https://shaveindex.com/en/product/maker/cedar")))
    }

    func testMatchingRequiresBothIndexAndProductIdentity() throws {
        let soap = try target()
        let index = try GearReferenceCatalog.wsdb.index(wsdbMap)
        XCTAssertEqual(index.links(for: soap.item).map(\.absoluteString),
                       ["https://wetshavingdatabase.com/software/maker-cedar-soap/"])
        let aftershave = try target(.afterShave)
        XCTAssertEqual(index.links(for: aftershave.item).first?.lastPathComponent, "maker-cedar-aftershave")
        let map = Data("""
        <urlset><loc>https://shaveindex.com/en/product/maker/cedar-shaving-soap</loc>
        <loc>https://shaveindex.com/en/product/maker/cedar-aftershave-balm</loc>
        <loc>https://shaveindex.com/en/product/maker/cedar-pre-shave-soap</loc></urlset>
        """.utf8)
        let urls = try GearReferenceCatalog.shaveIndex.index(map).links(for: soap.item)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["cedar-shaving-soap"])
        let wrong = try [page("Shaving soap", name: "Cedar II", fields: ["Base": "New"]),
                         page("Shaving soap", maker: "Another", fields: ["Base": "New"]),
                         page("Aftershave splash", fields: ["Scent notes": "Lavender"])]
        XCTAssertTrue(ReferenceProduct.review(wrong, for: soap).isEmpty)
        XCTAssertThrowsError(try GearReferenceCatalog.wsdb.index(Data("<html>blocked</html>".utf8)))
    }

    func testVariantsAndEvidenceOnlySuggestSafeFields() throws {
        let a = try page("Shaving soap", fields: ["Base": "V1", "Ingredient list": "Beef Tallow, Shea Butter",
                                                "Scent family": "Woody", "Scent notes": "Cedar"])
        let b = try page("Shaving soap", fields: ["Base": "V2", "Ingredient list": "Almond Oil",
                                                "Animal ingredients": "None listed"])
        let variants = ReferenceProduct.review([a,b], for: try target())
        let choices = variants.filter { $0.field == .soapBase }
        XCTAssertEqual(Set(choices.map(\.value)), ["V1", "V2"])
        XCTAssertTrue(choices.allSatisfy { $0.versionHint != nil })
        XCTAssertFalse(variants.contains { $0.field == .ingredients || $0.field == .soapFormula || $0.canAutoApply })
        let known = ReferenceProduct.review([a], for: try target(base: "V2"))
        XCTAssertEqual(Set(known.map(\.field)), [.scentNotes, .scentFamilies])
        let other = ReferenceProduct.review([b], for: try target())
        XCTAssertFalse(other.contains { $0.field == .soapFormula })
        let protected = ReferenceProduct.review([a], for: try target(attributes: ["ingredients": [], "soapFormula":["素皂"]]))
        XCTAssertFalse(protected.contains { [.ingredients,.soapFormula].contains($0.field) })
    }

    func testAlcoholIsNeverInferredFromAbsenceOrFattyAlcohols() throws {
        let t = try target(.afterShave)
        let balm = try page("Aftershave balm", fields: ["Ingredient list":"Aqua, Cetearyl Alcohol, Benzyl Alcohol",
                                                         "Alcohol":"No alcohol listed"])
        let splash = try page("Aftershave splash", fields: ["Ingredient list":"Aqua, SD Alcohol 40"])
        XCTAssertTrue(ReferenceProduct.review([balm], for: t).isEmpty)
        XCTAssertEqual(ReferenceProduct.review([splash], for: t).map(\.value), ["含酒精"])
        XCTAssertTrue(ReferenceProduct.review([splash, balm], for: t).isEmpty)
        let existing = try target(.afterShave, attributes: ["alcohol": ["无酒精"]])
        XCTAssertTrue(ReferenceProduct.review([splash], for: existing).isEmpty)
        XCTAssertTrue(try XCTUnwrap(splash.warning(for: existing.item)).excerpt.contains("SD Alcohol 40"))
        XCTAssertNil(balm.warning(for: existing.item))
    }

    func testSourceAgreementCountsCatalogsNotPagesAndDoesNotAutoApply() throws {
        let t = try target()
        let wsdb = try ReferenceProduct(data: wsdbPage,
            url: XCTUnwrap(URL(string: "https://wetshavingdatabase.com/software/maker-cedar-soap/")))
        let second = try page("Shaving soap", fields: ["Base":"Tallow Croap Shaving Soap with Shea Butter",
            "Ingredient list":"Shea Butter, Beef Tallow", "Scent notes":"Cedar, Pine"])
        let result = ReferenceProduct.review([wsdb, second], for: t)
        XCTAssertEqual(Set(result.filter(\.catalogsAgree).map(\.field)), [.soapFormula, .ingredients])
        XCTAssertTrue(result.filter { $0.field == .scentNotes }.allSatisfy { $0.versionHint != nil })
        XCTAssertFalse(result.contains { $0.field == .soapBase || $0.canAutoApply })
        XCTAssertFalse(ReferenceProduct.review([second, second], for: t).contains(where: \.catalogsAgree))
    }

    func testExistingVersionCanUseEquivalentBaseButNotAnotherRecipe() throws {
        let t = try target(base: "Ultra Premium Formula CK6")
        let a = try page("Shaving soap", fields: ["Base":"CK-6", "Fats & oils":"Coconut Oil"])
        let b = try page("Shaving soap", fields: ["Base":"CK-7", "Fats & oils":"Almond Oil"])
        XCTAssertEqual(ReferenceProduct.review([a], for: t).map(\.value), ["椰子油"])
        XCTAssertNil(a.warning(for: t.item))
        XCTAssertTrue(ReferenceProduct.review([b], for: t).isEmpty)
        XCTAssertNotNil(b.warning(for: t.item))
    }

    func testOfflinePreShaveCanUseUnambiguousSavedName() async throws {
        let service = GearReferenceService { _ in throw URLError(.notConnectedToInternet) }
        let oil = try target(.preShave, name: "柑橘须前油")
        let unknown = try target(.preShave, name: "Green Tea")
        let result = try await service.lookup([oil,unknown]) { _ in }
        XCTAssertEqual(result.proposals.map(\.value), ["须前油"])
        XCTAssertEqual(result.unavailableCatalogs.count, 2)
        XCTAssertEqual(result.unusedFields, 1)
        XCTAssertFalse(try XCTUnwrap(result.proposals.first).canAutoApply)
        XCTAssertNil(ReferenceProduct.texture("Pre-Shave Oil / Pre-Shave Cream"))
        let gel = try page("Pre-shave gel", name: "Cedar Pre-Shave Gel", fields: ["Scent":"Cedar"])
        XCTAssertEqual(ReferenceProduct.review([gel], for: try target(.preShave)).map(\.value), ["须前凝胶"])
    }

    func testCatalogUsesOnlyMatchedPublicURLsAndCachesResults() async throws {
        let requests = ReferenceRequests()
        let service = GearReferenceService { url in
            await requests.add(url)
            if url == GearReferenceCatalog.shaveIndex.sitemap { throw URLError(.cannotConnectToHost) }
            return url.pathExtension == "xml" ? wsdbMap : wsdbPage
        }
        let t = try target()
        for _ in 0..<2 {
            let report = try await service.lookup([t]) { _ in }
            XCTAssertEqual(report.unavailableCatalogs, ["ShaveIndex"])
            XCTAssertEqual(Set(report.proposals.map(\.value)), ["荤皂", "牛脂、乳木果脂", "雪松、薰衣草"])
            XCTAssertTrue(report.proposals.allSatisfy { !$0.canAutoApply && $0.sourceLinks.count == 1 })
        }
        let urls = await requests.urls
        XCTAssertEqual(urls.filter { $0.host == "wetshavingdatabase.com" }.count, 2)
        XCTAssertTrue(urls.allSatisfy { $0.scheme == "https" && $0.query == nil })
    }

    func testCancellationDoesNotReturnPartialResults() async throws {
        let service = GearReferenceService { _ in
            try await Task.sleep(for: .seconds(15))
            return wsdbMap
        }
        let t = try target()
        let task = Task { try await service.lookup([t]) { _ in } }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled lookup returned suggestions")
        } catch is CancellationError {}
    }

    @MainActor
    func testCatalogReviewRequiresExplicitSaveAndSupportsUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = JournalStore(dataDirectoryURL: directory, loadUserPreferences: false)
        let rule = GearOverride(brand: "Maker", name: "Cedar", model: "Cedar", notes: "keep")
        try store.updateGearItem(rawKeys:["剃须皂|cedar"],category:.soap,newOverride:rule).get()
        let item = try XCTUnwrap(store.gearItems(for: .soap).first)
        let t = try XCTUnwrap(GearMetadataTarget(item:item,in:store.database,requesting:[.ingredients,.scentNotes]))
        let service = GearReferenceService(catalogs: [.wsdb]) { $0.pathExtension == "xml" ? wsdbMap : wsdbPage }
        store.metadataBatch.start([t], store:store, method:.catalog, catalog:service)
        await store.metadataBatch.waitForCompletion()
        let report = try XCTUnwrap(store.metadataBatch.report)
        XCTAssertTrue(report.isCatalog)
        XCTAssertEqual(report.applied,0)
        XCTAssertNil(try store.repository.load()?.overrides["剃须皂|cedar"]?.scentNotes)
        let onlyNotes = report.proposals.filter { $0.field == .scentNotes }
        XCTAssertEqual(try store.applyGearMetadata(onlyNotes).applied,1)
        XCTAssertEqual(try store.applyGearMetadata(onlyNotes).applied,0)
        let saved = try XCTUnwrap(store.repository.load()?.overrides["剃须皂|cedar"])
        XCTAssertEqual(saved.scentNotes, "雪松、薰衣草")
        XCTAssertNil(saved.productAttributes?["ingredients"])
        XCTAssertEqual(saved.notes,"keep")
        try store.undoLastOverrideChange().get()
        XCTAssertNil(store.gearItems(for:.soap).first?.scentNotes)
    }
}
