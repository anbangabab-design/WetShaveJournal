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
        let savedLanguage = L10n.currentLanguage
        defer { L10n.currentLanguage = savedLanguage }
        for language in [AppLanguage.zhHans, .en] {
            L10n.currentLanguage = language
            for width: CGFloat in [320, 600, 809, 810, 820, 1214] {
                let dashboard = GearUsageDashboard(catalog: catalog, width: width)
                    .frame(width: width).fixedSize(horizontal: false, vertical: true)
                let view = NSHostingView(rootView: dashboard)
                let size = view.fittingSize
                let context = "language=\(language.rawValue), width=\(width)"
                XCTAssertGreaterThan(size.height, 90, context)
                XCTAssertLessThanOrEqual(size.height, width >= 810 ? 175 : 235, context)
            }
        }
    }
}
