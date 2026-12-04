import XCTest
@testable import WetShaveJournal

final class GearImportTests: XCTestCase {
    func testSoapMetadataRoundTripsWithChineseAndEnglishHeaders() throws {
        let csv = "category,name,status,soapBase,scentNotes\nsoap,Example,Wishlist,  Tallow  ,\"Cedar, rose\""
        let imported = try GearImportService.preview(data: Data(csv.utf8), fileExtension: "csv", existing: [])
        let rule = try XCTUnwrap(imported.added.first?.rule)
        XCTAssertEqual(rule.soapBase, "Tallow")
        XCTAssertEqual(rule.scentNotes, "Cedar, rose")
        XCTAssertEqual(rule.status, .wishlist)
        let db = JournalDatabase(overrides: ["剃须皂|example": rule])
        let exported = GearCatalogService.exportGearLibraryCSV(catalog: GearCatalogService.buildSnapshot(from: db, revision: 1))
        let reimported = try GearImportService.preview(data: Data(exported.utf8), fileExtension: "csv", existing: [])
        XCTAssertEqual(reimported.added.first?.rule.soapBase, rule.soapBase)
        XCTAssertEqual(reimported.added.first?.rule.scentNotes, rule.scentNotes)
        XCTAssertEqual(reimported.added.first?.rule.status, rule.status)
    }

    func testJSONContainersAndDuplicateRows() throws {
        let array = #"[{"category":"brush","brand":"Example","model":"B","brushMaterial":"badger","knotSize":"26mm"},{"分类":"剃须刷","品牌":"Example","型号":"B","刷毛":"獾毛","结径":"26mm"},12,{"category":"unknown","name":"B"},{"category":"soap"}]"#
        for json in [array, "{\"items\":\(array)}", "{\"gear\":\(array)}"] {
            let preview = try GearImportService.preview(data: Data(json.utf8), fileExtension: "json", existing: [])
            XCTAssertEqual(preview.count, 5)
            XCTAssertEqual(preview.added.count, 1)
            XCTAssertEqual(preview.skipped.count, 1)
            XCTAssertEqual(preview.issues.count, 3)
            XCTAssertEqual(preview.added.first?.rule.brushMaterial, .badger)
        }
    }

    func testXMLAttributesAndChildren() throws {
        let xml = """
        <gear><item category="soap" brand="A" model="B" isSample="true"/>
        <item><分类>剃须碗</分类><名称>A &amp; B</名称><备注><![CDATA[<detail>]]></备注></item>
        <item category="razor"/></gear>
        """
        let preview = try GearImportService.preview(data: Data(xml.utf8), fileExtension: "xml", existing: [])
        XCTAssertEqual(preview.added.map(\.category), [.soap, .bowl])
        XCTAssertEqual(preview.added.first?.rule.isSample, true)
        XCTAssertEqual(preview.added.last?.rule.notes, "<detail>")
        XCTAssertEqual(preview.issues.count, 1)
        XCTAssertThrowsError(try GearImportService.preview(data: Data("<gear><item>".utf8), fileExtension: "xml", existing: []))
    }

    @MainActor
    func testExportedCSVImportAndAtomicBackup() throws {
        let razor = GearOverride(brand: "Example", name: "Example R", model: "R", razorType: .de,
                                 isAdjustable: true, isSlant: true, material: "不锈钢", plateType: .sb,
                                 gapOrSpec: "0.85", status: .sold, notes: "Line 1, \"quoted\"\nLine 2")
        let brush = GearOverride(brand: "Example", name: "Example B", model: "B", handleBrand: "Maker",
                                 brushMaterial: .badger, badgerTreatment: BadgerTreatment.allCases.first,
                                 badgerBand: BadgerBand.allCases.first, knotSize: "26mm", knotShape: .fan)
        let source = JournalDatabase(overrides: ["剃须刀|exampler": razor, "剃须刷|exampleb": brush], pending: ["剃须刷|exampleb"])
        let csv = GearCatalogService.exportGearLibraryCSV(catalog: GearCatalogService.buildSnapshot(from: source, revision: 1))
        let data = Data(csv.utf8)
        let preview = try GearImportService.preview(data: data, fileExtension: "csv", existing: [])
        XCTAssertEqual(preview.issues, [])
        XCTAssertEqual(preview.added.count, 2)
        let dir = URL(fileURLWithPath: "/tmp/wsj-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = JournalStore(dataDirectoryURL: dir, loadUserPreferences: false)
        try store.save()
        let before = try Data(contentsOf: store.journalFileURL)
        XCTAssertEqual(try store.importGear(preview.added), 2)
        let backups = try FileManager.default.contentsOfDirectory(at: store.backupsDirectoryURL, includingPropertiesForKeys: nil)
        XCTAssertTrue(backups.contains { (try? Data(contentsOf: $0)) == before })
        XCTAssertEqual(store.exportGearLibraryCSV(), csv)
        XCTAssertEqual(try store.importGear(preview.added), 0)
        let second = try GearImportService.preview(data: data, fileExtension: "csv", existing: store.gearImportIdentities)
        XCTAssertEqual(second.skipped.count, 2)
        XCTAssertTrue(second.added.isEmpty)
    }

    func testCSVInvalidRowDoesNotHideNextItem() throws {
        let csv = "category,model\nsoap,B,extra\nsoap,\nbowl,Good"
        let preview = try GearImportService.preview(data: Data(csv.utf8), fileExtension: "csv", existing: [])
        XCTAssertEqual(preview.added.map(\.rule.name), ["Good"])
        XCTAssertEqual(preview.issues.count, 2)
    }

    func testBrandEntrySingletonAndActiveFirstSections() {
        let single = BrandMenuItems(["Only"], isInactive: { _ in false })
        XCTAssertEqual(single.single, "Only")
        let group = BrandMenuItems(["Sold", "Active", "Empty"], isInactive: { $0 != "Active" })
        XCTAssertNil(group.single)
        XCTAssertEqual(group.active, ["Active"])
        XCTAssertEqual(group.inactive, ["Sold", "Empty"])
    }
}
