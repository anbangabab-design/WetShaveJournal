import SwiftUI
import XCTest

@testable import WetShaveJournal

@MainActor
final class GearUsageDashboardTests: XCTestCase {
    func testLargeCollectionFitsWithoutGrowingThePage() throws {
        let day = JournalDateFormatter.isoDay.string(from: Date())
        let entries = (0..<75).map { id in
            JournalEntry(
                id: String(id), date: day,
                fields: [
                    JournalField(label: "剃须刀", value: "RazoRock Next Level 150++ MR Top \(id)")
                ])
        }
        let catalog = GearCatalogService.buildSnapshot(from: JournalDatabase(entries: entries), revision: 1)
        XCTAssertEqual(catalog.items(for: .razor).count, 75)
        for width: CGFloat in [320, 600, 820, 1214] {
            let dashboard = GearUsageDashboard(catalog: catalog, width: width)
                .frame(width: width).fixedSize(horizontal: false, vertical: true)
            let view = NSHostingView(rootView: dashboard)
            let size = view.fittingSize
            XCTAssertGreaterThan(size.height, 90)
            XCTAssertLessThanOrEqual(size.height, width >= 810 ? 175 : 235)
        }
    }
}
