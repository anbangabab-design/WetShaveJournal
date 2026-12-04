import XCTest
@testable import WetShaveJournal

final class GearUsageHistoryTests: XCTestCase {
    func testBrandHistoryGroupsTheSameEntryAndMatchesTheFilteredBrandTotal() throws {
        let alpha = GearOverride(brand: "Example", name: "Alpha")
        let bravo = GearOverride(brand: "Example", name: "Bravo")
        let comparison = JournalEntry(id: "a", date: "2026-12-03", fields: [
            JournalField(label: "剃须刀", value: "Alpha"),
            JournalField(label: "剃须刀1", value: "Alpha alias"),
            JournalField(label: "剃须刀2", value: "Bravo")
        ])
        let sameDay = JournalEntry(id: "b", date: comparison.date, fields: [
            JournalField(label: "剃须刀", value: "Alpha")
        ])
        let otherCategory = JournalEntry(id: "brush", date: "2026-12-02", fields: [
            JournalField(label: "剃须刷", value: "Example Brush")
        ])
        let db = JournalDatabase(entries: [sameDay, otherCategory, comparison], overrides: [
            "剃须刀|alpha": alpha,
            "剃须刀|alphaalias": alpha,
            "剃须刀|bravo": bravo,
            "剃须刷|examplebrush": GearOverride(brand: "Example", name: "Brush")
        ])
        let snapshot = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let group = try XCTUnwrap(snapshot.brandGroups(for: .razor).first)
        let history = snapshot.usageHistory(for: group)

        XCTAssertEqual(history.map(\.entryID), [comparison.id, sameDay.id])
        XCTAssertEqual(Set(try XCTUnwrap(history.first).gearNames), Set(group.items.map(\.canonicalDisplayName)))
        XCTAssertEqual(history.last?.gearNames.count, 1)
        XCTAssertEqual(history.reduce(0) { $0 + $1.gearNames.count }, group.totalUses)
        XCTAssertEqual(group.totalUses, 3)

        let filtered = try XCTUnwrap(GearCatalogService.brandGroups(for: group.items.filter { $0.name == "Bravo" }).first)
        let filteredHistory = snapshot.usageHistory(for: filtered)
        XCTAssertEqual(filteredHistory.map(\.entryID), [comparison.id])
        XCTAssertEqual(filteredHistory.first?.gearNames, filtered.items.map(\.canonicalDisplayName))
        XCTAssertEqual(filtered.totalUses, 1)
    }

    func testUsageDateIncludesTheYearOnlyForOtherYearsInBothLanguages() throws {
        let storedLanguage = L10n.currentLanguage
        defer { L10n.currentLanguage = storedLanguage }
        let today = try XCTUnwrap(JournalDateFormatter.isoDay.date(from: "2026-12-04"))

        L10n.currentLanguage = .zhHans
        XCTAssertEqual(L10n.gearUseDate("2026-12-03", relativeTo: today), "12 月 3 日")
        XCTAssertEqual(L10n.gearUseDate("2025-12-03", relativeTo: today), "2025 年 12 月 3 日")
        XCTAssertEqual(L10n.gearUseOrdinal(12), "第 12 次")

        L10n.currentLanguage = .en
        XCTAssertEqual(L10n.gearUseDate("2026-12-03", relativeTo: today), "Dec 3")
        XCTAssertEqual(L10n.gearUseDate("2025-12-03", relativeTo: today), "Dec 3, 2025")
        XCTAssertEqual(L10n.gearUseOrdinal(12), "12th use")
    }

    func testMultipleBrushesAndRepeatingAnAliasCountOncePerEntry() throws {
        let entry = JournalEntry(id: "comparison", date: "2026-12-03", fields: [
            JournalField(label: "剃须刷", value: "Athens"),
            JournalField(label: "剃须刷1", value: "Athens alias"),
            JournalField(label: "剃须刷2", value: "Star 86"),
            JournalField(label: "剃须刷3", value: "Selected Back"),
            JournalField(label: "剃须刷4", value: "Athens")
        ])
        let athens = GearOverride(brand: "Aerlinx", name: "Athens")
        let db = JournalDatabase(entries: [entry], overrides: [
            "剃须刷|athens": athens,
            "剃须刷|athensalias": athens
        ])
        let snapshot = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let brushes = snapshot.items(for: .brush)
        XCTAssertEqual(brushes.count, 3)
        XCTAssertEqual(brushes.map(\.count), [1, 1, 1])
        XCTAssertEqual(brushes, GearCatalogService.gearItems(for: .brush, in: db))

        let brush = try XCTUnwrap(brushes.first { $0.name == "Athens" })
        XCTAssertEqual(Set(brush.rawKeys), ["剃须刷|athens", "剃须刷|athensalias"])
        for item in brushes {
            XCTAssertEqual(snapshot.usageHistory(for: item), [GearUse(entryID: entry.id, date: entry.date, ordinal: 1)])
        }
    }

    func testMergingAliasesRebuildsAContinuousHistory() throws {
        let entries = [
            JournalEntry(id: "newer", date: "2026-12-03", fields: [JournalField(label: "剃须刷", value: "New Name")]),
            JournalEntry(id: "older", date: "2025-12-02", fields: [JournalField(label: "剃须刷", value: "Old Name")])
        ]
        let db = JournalDatabase(entries: entries, overrides: [
            "剃须刷|oldname": GearOverride(brand: "Brand", name: "Old Name"),
            "剃须刷|newname": GearOverride(brand: "Brand", name: "New Name")
        ])
        let initial = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let source = try XCTUnwrap(initial.items(for: .brush).first { $0.name == "Old Name" })
        let target = try XCTUnwrap(initial.items(for: .brush).first { $0.name == "New Name" })
        let plan = try GearMutationService.planMergeGearItem(source: source, into: target, in: db).get()
        let updated = GearCatalogService.buildSnapshot(from: plan.database, revision: 2)
        XCTAssertEqual(updated.items(for: .brush).count, 1)
        let item = try XCTUnwrap(updated.items(for: .brush).first)
        XCTAssertEqual(item.count, 2)
        XCTAssertEqual(updated.usageHistory(for: item).map(\.entryID), ["newer", "older"])
        XCTAssertEqual(updated.usageHistory(for: item).map(\.ordinal), [2, 1])
        for (entry, expectedOrdinal) in zip(entries, [2, 1]) {
            let raw = try XCTUnwrap(entry.fields.first?.value)
            let rule = GearCatalogService.resolveGear(category: .brush, rawValue: raw, in: plan.database).override
            let identity = GearIdentity(category: .brush, override: rule)
            XCTAssertEqual(updated.usageOrdinal(entryID: entry.id, identity: identity), expectedOrdinal)
        }
    }

    func testSameNameRazorVariantsHaveIndependentOrdinals() throws {
        let titanium = GearOverride(brand: "Brand", name: "Model", material: "钛合金")
        let brass = GearOverride(brand: "Brand", name: "Model", material: "黄铜")
        let comparison = JournalEntry(id: "both", date: "2026-12-03", fields: [
            JournalField(label: "剃须刀1", value: "Model Ti"),
            JournalField(label: "剃须刀2", value: "Model Brass")
        ])
        let earlier = JournalEntry(id: "first-ti", date: "2026-12-02", fields: [
            JournalField(label: "剃须刀", value: "Model Ti")
        ])
        let db = JournalDatabase(entries: [comparison, earlier], overrides: [
            "剃须刀|modelti": titanium,
            "剃须刀|modelbrass": brass
        ])
        let snapshot = GearCatalogService.buildSnapshot(from: db, revision: 1)
        XCTAssertEqual(snapshot.items(for: .razor).map(\.count), [2, 1])
        XCTAssertEqual(snapshot.usageOrdinal(entryID: comparison.id, identity: GearIdentity(category: .razor, override: titanium)), 2)
        XCTAssertEqual(snapshot.usageOrdinal(entryID: comparison.id, identity: GearIdentity(category: .razor, override: brass)), 1)
        XCTAssertNil(snapshot.usageOrdinal(entryID: earlier.id, identity: GearIdentity(category: .razor, override: brass)))
    }

    func testSameDayHistoryIsStableAndJumpTargetsTheExactEntryID() throws {
        let a = JournalEntry(id: "a", date: "2026-12-03", fields: [JournalField(label: "剃须皂", value: "Test Soap")])
        let b = JournalEntry(id: "b", date: a.date, fields: a.fields)
        var editedA = a
        editedA.updatedAt = "2026-12-04T02:00:00.000Z"
        for entries in [[b, a], [editedA, b]] {
            let db = JournalDatabase(entries: entries)
            let snapshot = GearCatalogService.buildSnapshot(from: db, revision: 1)
            let soap = try XCTUnwrap(snapshot.items(for: .soap).first)
            let history = snapshot.usageHistory(for: soap)
            XCTAssertEqual(history.map(\.entryID), entries.sorted(by: JournalEntry.timelineOrder).map(\.id))
            XCTAssertEqual(history.map(\.entryID), ["a", "b"])
            XCTAssertEqual(history.map(\.ordinal), [2, 1])

            let filteredJump = try XCTUnwrap(JournalEntryJump(entryID: history[1].entryID, entries: entries, visibleEntries: [a]))
            XCTAssertEqual(filteredJump.entry.id, b.id)
            XCTAssertTrue(filteredJump.clearsFilters)
            XCTAssertFalse(try XCTUnwrap(JournalEntryJump(entryID: history[0].entryID, entries: entries, visibleEntries: [a])).clearsFilters)
            XCTAssertNil(JournalEntryJump(entryID: "missing", entries: entries, visibleEntries: [a]))
        }
    }

    func testSetupIncludesNumberedFieldsAndUsesBowlFallbackOnlyWhenNeeded() {
        var entry = JournalEntry(id: "setup", date: "2026-12-03", fields: [
            JournalField(label: "剃须皂1", value: "Soap A"),
            JournalField(label: "剃须皂2", value: "Soap B"),
            JournalField(label: "须前1", value: "Prep A"),
            JournalField(label: "须前2", value: "Prep B"),
            JournalField(label: "须后1", value: "Finish A"),
            JournalField(label: "须后2", value: "Finish B"),
            JournalField(label: "剃须碗1", value: "无"),
            JournalField(label: "剃须碗2", value: "-"),
            JournalField(label: "起泡", value: "铜碗碗起")
        ])
        let database = JournalDatabase()
        let setup = GearCatalogService.setupFields(in: entry, database: database)
        XCTAssertEqual(setup.map(\.category), [.soap, .soap, .preShave, .preShave, .afterShave, .afterShave, .bowl])
        XCTAssertEqual(setup.last?.rawValue, "铜碗")
        entry.fields.append(JournalField(label: "剃须碗3", value: "Bowl A"))
        entry.fields.append(JournalField(label: "剃须碗4", value: "Bowl B"))
        XCTAssertEqual(GearCatalogService.setupFields(in: entry, database: database).filter { $0.category == .bowl }.map(\.rawValue), ["Bowl A", "Bowl B"])
    }

    func testLegacyBrushComparisonUsesConfirmedAliasesAndPreservesOthersWhenDeletingOne() throws {
        let star = GearOverride(brand: "Boti", name: "Star 86", isManuallyConfirmed: true)
        let entry = JournalEntry(id: "old-comparison", date: "2026-12-03", fields: [
            JournalField(label: "剃须刷", value: "甄选 雅典 明星86")
        ])
        var db = JournalDatabase(entries: [entry], overrides: [
            "剃须刷|甄选雅典明星86": star,
            "剃须刷|boti明星86": star,
            "剃须刷|阳森雅典24mm": GearOverride(brand: "Aerlinx", name: "Athens", isManuallyConfirmed: true),
            "剃须刷|fs甄选脊背毛28mm": GearOverride(brand: "Frank Shaving", name: "Selected Back", isManuallyConfirmed: true)
        ])
        let snapshot = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let brushes = snapshot.items(for: .brush)
        XCTAssertEqual(brushes.map(\.count), [1, 1, 1])
        let athens = try XCTUnwrap(brushes.first { $0.name == "Athens" })
        XCTAssertEqual(GearCatalogService.referencedEntryCount(for: athens, in: db), 1)
        let deleted = GearMutationService.planDeleteGearItem(athens, removeFromEntries: true, in: db)
        let remaining = GearCatalogService.gearItems(for: .brush, in: deleted.database)
        XCTAssertEqual(Set(remaining.filter { $0.count == 1 }.map(\.name)), ["Selected Back", "Star 86"])

        db.overrides["剃须刷|另一把甄选"] = GearOverride(brand: "Other", name: "Different Brush", isManuallyConfirmed: true)
        XCTAssertEqual(GearCatalogService.setupFields(in: entry, database: db).map(\.rawValue), ["甄选 雅典 明星86"])
    }
}
