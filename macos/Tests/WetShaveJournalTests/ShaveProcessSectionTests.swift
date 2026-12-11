import XCTest
@testable import WetShaveJournal

@MainActor
final class ShaveProcessSectionTests: XCTestCase {
    private var hotTowelTitle: String { L10n.t("热敷", "Hot Towel") }

    func testDetailShowsHotTowelOnlyWhenExplicitlyAffirmative() {
        let details = preparations(towel: " 是 ")
        XCTAssertEqual(details.filter { $0.title == hotTowelTitle }.map(\.value),
                       [L10n.t("是", "Yes")])
    }

    func testDetailOmitsUnfilledOrNegativeHotTowelEvenWhenLegacyTextMentionsIt() {
        for value in [nil, "", " \n\t", "否", "无", "-"] as [String?] {
            let details = preparations(towel: value, processText: "顺无痛BBS 这次跳过热敷")
            XCTAssertFalse(details.contains { $0.title == hotTowelTitle },
                           "Unexpected Hot Towel detail for \(String(describing: value))")
            XCTAssertTrue(details.contains {
                $0.title == L10n.t("浴后", "Post-Shower") && $0.value == L10n.t("否", "No")
            }, "The Hot Towel rule must not hide other negative preparation details")
        }
    }

    private func preparations(towel: String?, processText: String = "") -> [ShaveProcessSection.Preparation] {
        var fields = [
            JournalField(label: "是否浴后", value: "否"),
            JournalField(label: "过程", value: processText)
        ]
        if let towel {
            fields.append(JournalField(label: "是否热敷", value: towel))
        }
        let entry = JournalEntry(id: "test-shave-process", date: "2026-12-11", fields: fields)
        return ShaveProcessSection(entry: entry, process: ProcessParser.parse(entry.processText)).preparation
    }
}
