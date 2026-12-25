import XCTest
@testable import WetShaveJournal

@MainActor
final class JournalControlsTests: XCTestCase {
    func testFilterChipsAreIndependentOfSearchAndResetKeepsSearch() {
        var filters = JournalFilters(searchText: "Wolfman", result: .bbs, irritation: .mild, interval: .daily)
        XCTAssertEqual(filters.applied, [.result, .comfort, .interval])
        filters.remove(.comfort)
        XCTAssertNil(filters.irritation)
        XCTAssertEqual(filters.applied, [.result, .interval])
        filters.clearCriteria()
        XCTAssertEqual(filters.searchText, "Wolfman")
        XCTAssertTrue(filters.applied.isEmpty)
        XCTAssertTrue(filters.isActive)
        filters.searchText = "  "
        XCTAssertFalse(filters.isActive)
    }

    func testArrowsUseVisibleOrderEvenForSameDateAndMissingSelection() {
        let entries = ["z", "a", "b"].map { JournalEntry(id: $0, date: "2026-12-22", fields: []) }
        let middle = JournalNavigation(entries: entries, current: "a")
        XCTAssertEqual(middle.previous, "z")
        XCTAssertEqual(middle.next, "b")
        XCTAssertNil(JournalNavigation(entries: entries, current: "z").previous)
        XCTAssertNil(JournalNavigation(entries: entries, current: "b").next)
        XCTAssertNil(JournalNavigation(entries: [], current: "a").next)
        XCTAssertNil(JournalNavigation(entries: entries, current: "filtered").previous)
    }

    func testUnknownBrandsUseSilhouettesButRealBrandsKeepLogos() {
        for value in ["", "  ", " 品牌未注明", "无品牌"] {
            XCTAssertFalse(GearCardText.hasBrand(value))
        }
        XCTAssertTrue(GearCardText.hasBrand("Simpson"))
        XCTAssertTrue(GearCardText.hasBrand("仿刀"))
    }

    func testAppearanceDragClampsAtBothEnds() {
        let offsets: [CGFloat] = [-10, 0, 59, 60, 119, 120, 180, 200]
        XCTAssertEqual(offsets.map { AppearanceMode.segmentIndex(at: $0, width: 180) }, [0, 0, 0, 1, 1, 2, 2, 2])
    }

    func testOnlyRecordedShortSpecificationsAreDisplayed() {
        let gear = GearOverride(brand: "Local", name: "Example", productAttributes: [
            "scentFamilies": ["馥奇调"], "afterShaveType": ["须后乳"], "ingredients": ["secret"],
            "soapFormula": ["素皂"]
        ])
        XCTAssertEqual(GearCardText.journalSpecs(category: .soap, gear: gear),
                       [GearProductField.scentFamilies.display("馥奇调"), GearProductField.soapFormula.display("素皂")])
        XCTAssertEqual(GearCardText.journalSpecs(category: .afterShave, gear: gear),
                       [GearProductField.scentFamilies.display("馥奇调"), GearProductField.afterShaveType.display("须后乳")])
        XCTAssertTrue(GearCardText.journalSpecs(category: .bowl, gear: gear).isEmpty)
        var bowl = GearOverride(brand: "", name: "Bowl", material: "陶瓷")
        XCTAssertEqual(GearCardText.journalSpecs(category: .bowl, gear: bowl), [GearProductField.bowlType.display("陶瓷")])
        bowl.productAttributes = ["bowlType": []]
        XCTAssertTrue(GearCardText.journalSpecs(category: .bowl, gear: bowl).isEmpty)
    }
}
