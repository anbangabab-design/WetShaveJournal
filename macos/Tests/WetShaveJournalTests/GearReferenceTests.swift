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
        XCTAssertEqual(ReferenceProduct.review([balm], for: t).map(\.value), ["须后乳"])
        XCTAssertEqual(ReferenceProduct.review([splash], for: t).map(\.value), ["须后水", "含酒精"])
        XCTAssertTrue(ReferenceProduct.review([splash, balm], for: t).isEmpty)
        let existing = try target(.afterShave, attributes: ["alcohol": ["无酒精"]])
        XCTAssertEqual(ReferenceProduct.review([splash], for: existing).map(\.value), ["须后水"])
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

    func testCatalogTransliterationsAndLocalizedProductPathsStillRequireAProductMatch() throws {
        let db = JournalDatabase(overrides: [
            "剃须皂|one": GearOverride(brand: "PAA", name: "Doppelgänger Green Label", model: "Doppelgänger Green Label"),
            "剃须皂|two": GearOverride(brand: "SV1945", name: "Felce Aromatica", model: "Felce Aromatica")
        ])
        let items = GearCatalogService.gearItems(for: .soap, in: db)
        let index = try GearReferenceCatalog.shaveIndex.index(Data("""
            <urlset>
              <loc>https://shaveindex.com/en/product/phoenix-artisan-accoutrements/doppelgaenger-green-label-rasierseife</loc>
              <loc>https://shaveindex.com/en/product/phoenix-artisan-accoutrements/doppelgaenger-green-label-shave-soap-and-aftershave</loc>
              <loc>https://shaveindex.com/en/product/saponificio-varesino/aromatic-fern-shaving-soap-150g</loc>
            </urlset>
            """.utf8))
        XCTAssertEqual(items.flatMap { index.links(for: $0) }.count, 2)
        let fern = try page("Shaving soap", name: "Aromatic Fern Shaving Soap", maker: "Saponificio Varesino",
                            fields: ["Scent": "Aromatic Fern", "Scent family": "Fougère"])
        XCTAssertTrue(fern.matches(try XCTUnwrap(items.first { $0.brand == "SV1945" })))
        let reserve = try page("Shaving soap", name: "Cedar Reserve Shaving Soap", fields: ["Scent": "Cedar"])
        XCTAssertFalse(reserve.matches(try target().item))
        let escaped = try page("Shaving soap", name: "Cedar &amp; Moss Shaving Soap", fields: [:])
        XCTAssertTrue(escaped.matches(try target(name: "Cedar & Moss").item))
    }

    func testSpecificFormGatesAlcoholAndManualClearSurvives() throws {
        let splash = try page("Aftershave splash", fields: ["Ingredient list": "Grain Alcohol"])
        let balm = try page("Aftershave balm", fields: ["Alcohol": "Alcohol-free"])
        let known = try target(.afterShave, attributes: ["afterShaveType": ["须后水"]])
        XCTAssertEqual(ReferenceProduct.review([balm, splash], for: known).map(\.value), ["含酒精"])
        let generic = try page("Aftershave", fields: ["Ingredient list": "Alcohol"])
        XCTAssertTrue(ReferenceProduct.review([generic], for: known).isEmpty)
        let unknown = try target(.afterShave)
        let mixed = ReferenceProduct.review([generic, balm], for: unknown)
        XCTAssertEqual(mixed.filter { $0.field == .alcohol }.map(\.value), ["无酒精"])
        let cleared = try target(.afterShave, attributes: ["afterShaveType": [], "alcohol": []])
        XCTAssertTrue(ReferenceProduct.review([splash], for: cleared).isEmpty)
        let conflicting = try page("Aftershave balm", name: "Cedar Aftershave Splash",
                                   fields: ["Ingredient list": "Grain Alcohol"])
        XCTAssertTrue(ReferenceProduct.review([conflicting], for: try target(.afterShave)).isEmpty)
    }

    func testAIUsesAlcoholEvidenceOnlyForMatchingForm() throws {
        let t = try target(.afterShave, attributes: ["afterShaveType": ["须后水"]])
        func values(_ form: String, _ ingredient: String) throws -> [String] {
            let url = try XCTUnwrap(URL(string: "https://maker.com/cedar-" + form))
            let citation = GearMetadataResponse.Evidence(url: url.absoluteString,
                excerpt: "Cedar \(form) · \(ingredient)", supports: true)
            let suggestion = GearMetadataResponse.Suggestion(field: "alcohol",
                terms: [.init(original: ingredient, value: "含酒精")], sources: [citation], versionHint: nil)
            let result = AIChatCompletionResult(content: "", actualModel: "test",
                webSearchEvidence: .verifiedWithSources, citationURLs: [url])
            return GearMetadataResponse.Item(id: 0, name: "Cedar", suggestions: [suggestion])
                .proposals(for: t, fields: ["alcohol"], completion: result).map(\.value)
        }
        XCTAssertEqual(try values("splash", "Alcohol Denat."), ["含酒精"])
        XCTAssertTrue(try values("balm", "Alcohol Denat.").isEmpty)
        XCTAssertTrue(try values("splash", "Cetyl Alcohol").isEmpty)
        XCTAssertTrue(try values("splash", "Alcohol-free").isEmpty)
        XCTAssertTrue(try values("aftershave", "Ethanol").isEmpty)
    }

    func testNewFamiliesAndIngredientsRespectRecipeDifferences() throws {
        let horse = try page("Shaving soap", fields: ["Scent family": "Aromatic / Herbal", "Fats & oils": "Horse oil, Shea butter"])
        XCTAssertEqual(Set(ReferenceProduct.review([horse], for: try target()).map(\.value)),
                       ["芳香草本调", "荤皂", "马油、乳木果脂"])
        XCTAssertEqual(ReferenceProduct.review([horse], for: try target(attributes: ["soapFormula": ["素皂"]])).map(\.value),
                       ["芳香草本调"])
        let version = try page("Shaving soap", fields: ["Base": "C4", "Ingredient list": "Beef tallow"])
        XCTAssertTrue(ReferenceProduct.review([version], for: try target(base: "C4+")).isEmpty)
        let wrongLabel = try page("Shaving soap", name: "Cedar (C4+)", fields: ["Base": "C4", "Scent": "Cedar"])
        XCTAssertFalse(wrongLabel.matches(try target().item))
    }

    func testScentFamiliesAreSingleAndSeparateFromTraditionalStyles() throws {
        let field = GearProductField.scentFamilies
        XCTAssertTrue(Set(field.options).isDisjoint(with: GearProductField.shavingStyle.options))
        XCTAssertEqual(field.normalized(["理发店", "柑橘调", "花香调"]), ["柑橘调"])
        XCTAssertEqual(field.normalized(["花香调", "无香"]), ["无香"])
        let rule = GearOverride(brand: "Maker", name: "Test", model: "Test", scentNotes: "皮革、佛手柑",
                                productAttributes: ["scentFamilies": ["理发店", "皮革/烟草", "花香调"]])
        let cleaned = GearSanitizer.sanitizeOverride(rule, category: .soap)
        XCTAssertEqual(cleaned.productAttributes, ["scentFamilies": ["皮革调"], "shavingStyle": ["理发店"]])
        XCTAssertEqual(cleaned.scentNotes, rule.scentNotes)
        let decoded = try JSONDecoder().decode(GearOverride.self, from: JSONEncoder().encode(cleaned))
        XCTAssertEqual(GearSanitizer.sanitizeOverride(decoded, category: .soap), cleaned)
        XCTAssertEqual(ScentTaxonomy.current(["scentFamilies": ["月桂朗姆"]], notes: nil), ["shavingStyle": ["月桂朗姆"]])
        XCTAssertEqual(ScentTaxonomy.primary(["东方调"]), "琥珀调")
        XCTAssertEqual(ScentTaxonomy.primary(["水生/清新"], notes: "海洋、佛手柑"), "水生调")
        XCTAssertNil(ScentTaxonomy.primary(["水生/清新"], notes: "清新"))
        XCTAssertNil(ScentTaxonomy.primary(["皮革/烟草"], notes: "烟草、皮革"))
        XCTAssertEqual(ScentTaxonomy.primary(["皮革/烟草"], notes: "雪茄"), "烟草调")
    }

    func testScentLookupRequiresEvidenceForEachDimension() throws {
        let t = try target()
        func family(_ name: String, notes: String = "") throws -> [GearMetadataField: String] {
            let source = try page("Shaving soap", fields: ["Scent family": name, "Scent notes": notes])
            return Dictionary(uniqueKeysWithValues: ReferenceProduct.review([source], for: t)
                .filter { $0.field != .scentNotes }.map { ($0.field, $0.value) })
        }
        XCTAssertEqual(try family("Bay Rum"), [.shavingStyle: "月桂朗姆"])
        XCTAssertEqual(try family("Barbershop"), [.shavingStyle: "理发店"])
        XCTAssertEqual(try family("Fougère"), [.scentFamilies: "馥奇调"])
        XCTAssertEqual(try family("Tobacco"), [.scentFamilies: "烟草调"])
        XCTAssertEqual(try family("Leather / Tobacco", notes: "Leather, Almond"), [.scentFamilies: "皮革调"])
        XCTAssertTrue(try family("Leather / Tobacco", notes: "Leather, Cigar").isEmpty)
        XCTAssertTrue(try family("Fresh").isEmpty)
        XCTAssertTrue(try family("Eau de Cologne").isEmpty)
        XCTAssertNil(try target(name: "Cologne").nameStyleProposal)
        XCTAssertEqual(try target(name: "Bay Rum").nameStyleProposal?.value, "月桂朗姆")
        XCTAssertNil(t.excluding(t.fields.subtracting([.shavingStyle])))
        XCTAssertEqual(ScentEstimate.family(notes: "玫瑰木"), "木质调")
        XCTAssertEqual(ScentEstimate.family(notes: "柠檬草"), "芳香草本调")
        XCTAssertNil(ScentEstimate.family(notes: "烟熏、熏香"))
        XCTAssertEqual(ScentEstimate.family(notes: "Cigar, tobacco"), "烟草调")
    }

    func testScentFillSkipsClearsConflictsAndOutdatedSuggestions() throws {
        let key = "剃须皂|test"
        var db = JournalDatabase(overrides: [key: GearOverride(brand: "Maker", name: "Cedar", model: "Cedar")])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
        let style = GearMetadataProposal(item: item, field: .shavingStyle, value: "理发店", original: "Barbershop")
        let none = GearMetadataProposal(item: item, field: .scentFamilies, value: "无香", original: "Unscented")
        let wood = GearMetadataProposal(item: item, field: .scentFamilies, value: "木质调", original: "Woody")
        for proposals in [[none, style], [style, none]] {
            XCTAssertEqual(GearMutationService.planMetadataFill(proposals, in: db).written.map(\.field), [.scentFamilies])
        }
        let saved = GearMutationService.planMetadataFill([style, wood], in: db)
        XCTAssertEqual(saved.applied, 2)
        XCTAssertEqual(saved.database.overrides[key]?.productAttributes, ["shavingStyle":["理发店"], "scentFamilies":["木质调"]])
        for attributes in [["scentFamilies": ["无香"]], ["scentFamilies": []], ["shavingStyle": []]] {
            db.overrides[key]?.productAttributes = attributes
            let live = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
            XCTAssertNil(GearMetadataTarget(item: live, in: db, requesting: [.shavingStyle]))
            XCTAssertEqual(GearMutationService.planMetadataFill([style, wood], in: db).applied, 0)
        }
        db.overrides[key]?.productAttributes = ["scentFamilies": ["木质调"]]
        db.overrides[key]?.scentNotes = "雪松"
        let live = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
        XCTAssertNil(GearMetadataTarget(item: live, in: db, requesting: [.scentFamilies, .scentNotes, .shavingStyle]))
    }

    func testAIRejectsMixedOrUnsupportedScentLabels() throws {
        let t = try target()
        let url = try XCTUnwrap(URL(string: "https://maker.com/cedar"))
        let completion = AIChatCompletionResult(content: "", actualModel: "test",
                                               webSearchEvidence: .verifiedWithSources, citationURLs: [url])
        func proposed(_ field: GearMetadataField, _ raw: String, _ values: [String]) -> String? {
            let suggestion = GearMetadataResponse.Suggestion(field: field.rawValue,
                terms: values.map { .init(original: raw, value: $0) },
                sources: [.init(url: url.absoluteString, excerpt: "Cedar · \(raw)", supports: true)], versionHint: nil)
            return suggestion.proposal(for: t.item, field: field, completion: completion)?.value
        }
        XCTAssertNil(proposed(.scentFamilies, "Barbershop", ["馥奇调"]))
        XCTAssertNil(proposed(.scentFamilies, "Fresh", ["水生调"]))
        XCTAssertNil(proposed(.scentFamilies, "Leather", ["皮革调", "烟草调"]))
        XCTAssertNil(proposed(.scentFamilies, "Leather", ["烟草调"]))
        XCTAssertNil(proposed(.shavingStyle, "Eau de Cologne", ["古龙"]))
        XCTAssertEqual(proposed(.shavingStyle, "Bay Rum", ["月桂朗姆"]), "月桂朗姆")
        XCTAssertEqual(proposed(.scentFamilies, "Oriental", ["琥珀调"]), "琥珀调")
    }

    func testSoapClassificationDependsOnFatRatherThanEveryAnimalIngredient() throws {
        let t = try target()
        for oil in ["Beef Tallow", "Goose Fat", "Horse Oil", "Duck Fat", "Lanolin (Wool Wax)", "Potassium Lanolate",
                    "Sodium Tallowate", "羊毛脂", "鵝油", "鹅油", "动物脂肪酸钾", "和牛牛脂"] {
            let p = try page("Shaving soap", fields: ["Ingredient list": "Aqua, Shea Butter, \(oil)"])
            XCTAssertEqual(ReferenceProduct.review([p], for: t).first { $0.field == .soapFormula }?.value, "荤皂", oil)
        }
        let plant = try page("Shaving soap", fields: ["Ingredient list":
            "Stearic Acid, Aqua, Cera Alba, Honey, Goat Milk, Hydrolyzed Silk, Avocado Oil, Shea Butter"])
        let fields = ReferenceProduct.review([plant], for: t)
        XCTAssertEqual(fields.first { $0.field == .soapFormula }?.value, "素皂")
        XCTAssertTrue(fields.first { $0.field == .ingredients }?.value.contains("蜂蜡") == true)
        XCTAssertEqual(SoapFatRule.classify("牛油果油、乳木果脂、羊奶、蚕丝、蜂蜜、蜂蜡"), "素皂")
        XCTAssertEqual(SoapFatRule.classify("水、甘油、棕榈酸、硬脂酸、氢氧化钾、肉豆蔻酸、月桂酸"), "素皂")
        XCTAssertEqual(SoapFatRule.classify("椰子油、甘油、果脂、水、奶、蜂蜜、蓖麻油、香精、羊毛脂"), "荤皂")
        for text in ["", "Unknown", "non-tallow", "Tallow-free", "Vegan alternatives", "蜂蜜", "牛油果油、…"] {
            XCTAssertNil(SoapFatRule.classify(text), text)
        }
    }

    func testStoredIngredientAndSavedFormulaAreRespected() throws {
        let local = try target(attributes: ["ingredients": ["羊毛脂"]])
        let plant = try page("Shaving soap", fields: ["Ingredient list": "Water, Coconut Oil, Shea Butter"])
        XCTAssertEqual(ReferenceProduct.review([plant], for: local).map(\.value), ["荤皂"])
        let hints = try target(attributes: ["ingredients": ["乳木果脂", "椰子油"]])
        let estimate = try XCTUnwrap(ReferenceProduct.review([], for: hints).first)
        XCTAssertEqual(estimate.value, "素皂")
        XCTAssertNotNil(estimate.versionHint)
        XCTAssertFalse(estimate.canAutoApply)
        let cleared = try target(attributes: ["ingredients":["羊毛脂"], "soapFormula":[]])
        XCTAssertNil(SoapFatRule.localProposal(for: cleared))
        let other = try page("Shaving soap", fields: ["Animal ingredients":"Goat Milk, Silk, Honey"])
        XCTAssertFalse(ReferenceProduct.review([other], for: try target()).contains { $0.field == .soapFormula })
    }

    func testSoapFillRejectsStaleOrContradictoryIngredientEvidence() throws {
        let key = "剃须皂|test"
        var db = JournalDatabase(overrides: [key:GearOverride(brand:"Maker",name:"Cedar",model:"Cedar")])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for:.soap,in:db).first)
        let veggie = GearMetadataProposal(item:item,field:.soapFormula,value:"素皂",original:"vegan")
        let fats = GearMetadataProposal(item:item,field:.ingredients,value:"羊毛脂、蓖麻油",original:"Lanolin, Castor Oil")
        for pair in [[veggie, fats], [fats, veggie]] {
            let plan = GearMutationService.planMetadataFill(pair,in:db)
            XCTAssertEqual(plan.written.map(\.field), [.ingredients])
        }
        db.overrides[key]?.productAttributes = ["ingredients":["鹅油"]]
        XCTAssertEqual(GearMutationService.planMetadataFill([veggie], in:db).applied, 0)
        db.overrides[key]?.productAttributes = ["soapFormula":["素皂"]]
        XCTAssertEqual(GearMutationService.planMetadataFill([fats], in:db).applied, 0)
    }

    func testAIFormulaHasToBeSupportedByTheIngredient() throws {
        let t = try target()
        func check(_ original: String, _ value: String) throws -> [String] {
            let url = try XCTUnwrap(URL(string:"https://maker.com/cedar"))
            let s = GearMetadataResponse.Suggestion(field:"soapFormula", terms:[.init(original:original,value:value)],
                sources:[.init(url:url.absoluteString,excerpt:"Cedar · \(original)", supports:true)],versionHint:nil)
            let completion = AIChatCompletionResult(content:"",actualModel:"test",
                webSearchEvidence:.verifiedWithSources,citationURLs:[url])
            return GearMetadataResponse.Item(id:0,name:"Cedar",suggestions:[s])
                .proposals(for:t,fields:["soapFormula"],completion:completion).map(\.value)
        }
        XCTAssertEqual(try check("Sodium Tallowate", "荤皂"), ["荤皂"])
        XCTAssertEqual(try check("Lanolin", "荤皂"), ["荤皂"])
        XCTAssertTrue(try check("Beeswax", "荤皂").isEmpty)
        XCTAssertTrue(try check("Sheep Milk", "荤皂").isEmpty)
        XCTAssertTrue(try check("Tallow-free", "素皂").isEmpty)
        XCTAssertTrue(try check("Aqua, Coconut Oil, Lanolin", "素皂").isEmpty)
        XCTAssertEqual(try check("Aqua, Coconut Oil, Beeswax", "素皂"), ["素皂"])
    }

    func testOfflineFormulaRequiresExactMakerAndSavedRecipeAndIndividualReview() throws {
        func lookup(_ brand: String, _ base: String) throws -> [GearMetadataProposal] {
            let db = JournalDatabase(overrides: ["剃须皂|sample": GearOverride(brand: brand, name: "Sample", soapBase: base)])
            let item = try XCTUnwrap(GearCatalogService.gearItems(for: .soap, in: db).first)
            let t = try XCTUnwrap(GearMetadataTarget(item: item, in: db, requesting: Set(GearMetadataField.allCases)))
            return ReferenceProduct.review([], for: t)
        }
        let result = try lookup("Ethos Grooming Essentials", "F Base")
        XCTAssertEqual(Set(result.map(\.field)), [.soapFormula, .ingredients])
        XCTAssertTrue(result.allSatisfy { !$0.sourceLinks.isEmpty && $0.versionHint != nil && !$0.canAutoApply })
        XCTAssertTrue(try lookup("Other", "F Base").isEmpty)
        XCTAssertTrue(try lookup("Ethos", "F Base V2").isEmpty)
        let velvet = try lookup("LAXO", "Velvet")
        XCTAssertEqual(velvet.first { $0.field == .soapFormula }?.value, "荤皂")
        XCTAssertTrue(velvet.first { $0.field == .ingredients }?.value.contains("鹅油") == true)
        XCTAssertTrue(try lookup("LAXO", "Mist V2").isEmpty)
    }

    func testSeparateScentRecordOnlyFillsGapsAndCannotSupplyRecipeOrAlcohol() async throws {
        let url = "https://shaveindex.com/en/scent/maker/cedar"
        let map = Data("<urlset><loc>\(url)</loc><loc>\(url)-reserve</loc></urlset>".utf8)
        let data = Data("""
            <script type="application/ld+json">{"@type":"WebPage","mainEntity":{
            "@type":"Thing","url":"\(url)","name":"Cedar","category":"Scent","brand":{"name":"Maker"},
            "additionalProperty":[{"name":"Scent family","value":"Woody"},{"name":"Scent notes","value":"Cedar"},
            {"name":"Ingredient list","value":"Beef Tallow, Alcohol"},{"name":"Base","value":"V3"}]}}</script>
            """.utf8)
        let service = GearReferenceService(catalogs: [.wsdb, .scents]) { request in
            if request == GearReferenceCatalog.scents.sitemap { return map }
            if request.absoluteString == url { return data }
            return request.pathExtension == "xml" ? wsdbMap : wsdbPage
        }
        let soap = try target()
        let report = try await service.lookup([soap]) { _ in }
        XCTAssertEqual(report.proposals.filter { $0.field == .scentNotes }.map(\.value), ["雪松、薰衣草"])
        let family = try XCTUnwrap(report.proposals.first { $0.field == .scentFamilies })
        XCTAssertEqual(family.value, "木质调")
        XCTAssertNotNil(family.versionHint)
        XCTAssertFalse(family.canAutoApply)
        XCTAssertFalse(report.proposals.contains { $0.field == .soapBase })
        let scent = try ReferenceProduct(data: data, url: XCTUnwrap(URL(string: url)))
        let splash = try target(.afterShave)
        XCTAssertEqual(Set(ReferenceProduct.review([scent], for: splash).map(\.field)), [.scentNotes, .scentFamilies])
        XCTAssertThrowsError(try ReferenceProduct(data: data, url: XCTUnwrap(URL(string: url + "-reserve"))))
    }

    func testWrongSoapLinksCannotBeReusedEvenIfTheyChangeAfterLookup() async throws {
        let key = "剃须皂|cedar"
        var db = JournalDatabase(overrides: [
            key: GearOverride(brand: "Maker", name: "Cedar", model: "Cedar", scentNotes: "雪松"),
            "须后|cedar": GearOverride(brand: "Maker", name: "Cedar", model: "Cedar", productAttributes: ["linkedSoap": [key]])
        ])
        let item = try XCTUnwrap(GearCatalogService.gearItems(for: .afterShave, in: db).first)
        let t = try XCTUnwrap(GearMetadataTarget(item: item, in: db, requesting: [.scentNotes]))
        let result = try await GearReferenceService(catalogs: []).lookup([t]) { _ in }
        XCTAssertEqual(result.proposals.map(\.value), ["雪松"])
        XCTAssertFalse(try XCTUnwrap(result.proposals.first).canAutoApply)
        db.overrides[key]?.model = "Rose"
        XCTAssertNil(GearMetadataTarget(item: item, in: db, requesting: [.scentNotes])?.matchingSoap)
        XCTAssertEqual(GearMutationService.planMetadataFill(result.proposals, in: db).applied, 0)
        db.overrides[key]?.model = "Cedar"
        db.overrides[key]?.brand = "Other"
        XCTAssertNil(GearMetadataTarget(item: item, in: db, requesting: [.scentNotes])?.matchingSoap)
    }

    func testCombinedLookupOnlySendsGapsAndKeepsCatalogWhenAIUnavailable() async throws {
        let service = GearReferenceService(catalogs: [.wsdb]) { $0.pathExtension == "xml" ? wsdbMap : wsdbPage }
        let config = AIConfig(enabled: true, preset: .custom, baseURL: "https://example.invalid/v1",
                              model: "gemini-2.5-pro", apiKey: "test", enableWebSearch: false, enableGoogleSearch: true)
        let transport = MockAITransport(handlers: [{ request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
            let input = try XCTUnwrap(messages.last?["content"] as? String)
            let products = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(input.utf8)) as? [[String: Any]])
            XCTAssertEqual(products.count, 1)
            XCTAssertEqual(products.first?["fields"] as? [String], ["scentFamilies", "shavingStyle", "soapBase"])
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }])
        let ai = WebGearRecognizer(transport: transport, enableFreeCommunityFallback: false)
        let t = try target()
        let allFound = try XCTUnwrap(t.excluding([.soapBase, .scentFamilies]))
        let first = try await MetadataLookup.catalogThenAI.lookup([allFound], config: config, recognizer: ai, catalog: service) { _ in }
        XCTAssertEqual(transport.requestCount, 0)
        XCTAssertEqual(first.proposals.count, 3)
        let mixed = try await MetadataLookup.catalogThenAI.lookup([t], config: config, recognizer: ai, catalog: service) { _ in }
        XCTAssertTrue(mixed.isCatalog && mixed.usedAIFallback)
        XCTAssertEqual(mixed.proposals.count, 3)
        XCTAssertEqual(mixed.applied, 0)
        XCTAssertEqual(transport.requestCount, 1)
        XCTAssertNotNil(mixed.stopReason)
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
