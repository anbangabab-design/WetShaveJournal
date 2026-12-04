import XCTest
@testable import WetShaveJournal

final class GearOrderingAndMergeTests: XCTestCase {

    private func makeItem(
        id: String,
        category: GearCategory = .razor,
        brand: String,
        name: String? = nil,
        model: String,
        count: Int = 1,
        lastUsedDate: String = "",
        rawKeys: [String]? = nil,
        razorType: RazorType? = nil,
        material: String? = nil,
        plateType: PlateType? = nil,
        gapOrSpec: String? = nil,
        bladeType: BladeType? = nil,
        brushMaterial: BrushMaterial? = nil,
        isSample: Bool = false,
        status: GearStatus? = nil
    ) -> GearItem {
        let resolvedName = name ?? "\(brand) \(model)"
        let resolvedStatus = status ?? (category == .blade ? .inStock : .active)
        return GearItem(
            id: id,
            category: category,
            canonicalKey: id,
            brand: brand,
            name: resolvedName,
            model: model,
            count: count,
            lastUsedDate: lastUsedDate,
            rawKeys: rawKeys ?? [id],
            isPending: false,
            razorType: razorType,
            isAdjustable: false,
            isSlant: false,
            material: material,
            plateType: plateType,
            gapOrSpec: gapOrSpec,
            bladeType: bladeType,
            handleBrand: nil,
            brushMaterial: brushMaterial,
            badgerTreatment: nil,
            badgerBand: nil,
            knotSize: nil,
            knotShape: nil,
            isSample: isSample,
            status: resolvedStatus,
            notes: nil,
            recognizedSource: nil,
            isManuallyConfirmed: false
        )
    }

    // MARK: - 器材库多维排序测试

    func testGearOrderingUsageRecentNeglectedNameAndActivePriority() {
        let activeFrequentRecent = makeItem(
            id: "r1", brand: "Wolfman", model: "WR2 1.25",
            count: 20, lastUsedDate: "2026-12-01", razorType: .de, status: .active
        )
        let activeOldDusty = makeItem(
            id: "r2", brand: "Blackland", model: "Vector",
            count: 5, lastUsedDate: "2025-03-10", razorType: .seAC, status: .active
        )
        let activeNeverUsed = makeItem(
            id: "r3", brand: "Aylsworth", model: "Apex",
            count: 0, lastUsedDate: "", razorType: .de, status: .active
        )
        let borrowedMid = makeItem(
            id: "r4", brand: "Blutt", model: "BR-1 0.99",
            count: 15, lastUsedDate: "2026-11-20", razorType: .de, status: .borrowed
        )
        let soldMostUsedOldest = makeItem(
            id: "r5", brand: "Alpha", model: "Outlaw",
            count: 50, lastUsedDate: "2024-01-01", razorType: .de, status: .sold
        )

        let items = [soldMostUsedOldest, activeNeverUsed, borrowedMid, activeOldDusty, activeFrequentRecent]

        // 1. 使用次数（在用优先 -> 已出即使 50 次也沉底）
        let byUsesActiveFirst = GearOrdering.sortItems(items, by: .usageCount, prioritizeActive: true)
        XCTAssertEqual(byUsesActiveFirst.map(\.id), ["r1", "r2", "r3", "r4", "r5"])

        // 使用次数（关闭在用优先 -> 纯按次数高到低）
        let byUsesMixed = GearOrdering.sortItems(items, by: .usageCount, prioritizeActive: false)
        XCTAssertEqual(byUsesMixed.map(\.id), ["r5", "r1", "r4", "r2", "r3"])

        // 2. 最近使用（最近用过排前，从未使用排后，在用优先）
        let byRecentActiveFirst = GearOrdering.sortItems(items, by: .recentlyUsed, prioritizeActive: true)
        XCTAssertEqual(byRecentActiveFirst.map(\.id), ["r1", "r2", "r3", "r4", "r5"])

        let byRecentMixed = GearOrdering.sortItems(items, by: .recentlyUsed, prioritizeActive: false)
        XCTAssertEqual(byRecentMixed.map(\.id), ["r1", "r4", "r2", "r5", "r3"])

        // 3. 吃灰最久（在用器材中距今最久未用的排前，从未使用排在有日期的在用器材之后，已出沉底）
        let byNeglected = GearOrdering.sortItems(items, by: .mostNeglected, prioritizeActive: true)
        XCTAssertEqual(byNeglected.map(\.id), ["r2", "r1", "r3", "r4", "r5"])

        // 4. 名称 A–Z（按品牌/型号字典序；在用优先时先排在用 A–Z 再借用再已出）
        let byNameActiveFirst = GearOrdering.sortItems(items, by: .nameAZ, prioritizeActive: true)
        XCTAssertEqual(byNameActiveFirst.map(\.id), ["r3", "r2", "r1", "r4", "r5"])

        let byNameMixed = GearOrdering.sortItems(items, by: .nameAZ, prioritizeActive: false)
        XCTAssertEqual(byNameMixed.map(\.id), ["r5", "r3", "r2", "r4", "r1"])
    }

    func testGearOrderingSpecTypeAcrossCategoriesAndTypeSectionsConsistency() {
        // 剃须刀按 RazorType（DE < SE·AC < Straight < 未标注）
        let razors = [
            makeItem(id: "nilType", brand: "Custom", model: "Mystery", count: 10, razorType: nil, status: .active),
            makeItem(id: "straight", brand: "Koraat", model: "Piggy", count: 12, razorType: .straight, status: .active),
            makeItem(id: "seAC", brand: "Blackland", model: "Vector", count: 8, razorType: .seAC, status: .active),
            makeItem(id: "deSold", brand: "Wolfman", model: "WR1", count: 30, razorType: .de, status: .sold),
            makeItem(id: "deActive", brand: "Blutt", model: "BR-1", count: 4, razorType: .de, status: .active)
        ]

        let sortedRazorsActiveFirst = GearOrdering.sortItems(razors, by: .specType, prioritizeActive: true)
        XCTAssertEqual(sortedRazorsActiveFirst.map(\.id), ["deActive", "seAC", "straight", "nilType", "deSold"])

        let razorSectionsActiveFirst = GearOrdering.typeSections(for: razors, category: .razor, prioritizeActive: true)
        XCTAssertEqual(razorSectionsActiveFirst?.flatMap(\.items).map(\.id), sortedRazorsActiveFirst.map(\.id))
        XCTAssertEqual(razorSectionsActiveFirst?.count, 5) // DE, SE·AC, Straight, Unspecified, Sold

        let sortedRazorsMixed = GearOrdering.sortItems(razors, by: .specType, prioritizeActive: false)
        XCTAssertEqual(sortedRazorsMixed.map(\.id), ["deSold", "deActive", "seAC", "straight", "nilType"])
        let razorSectionsMixed = GearOrdering.typeSections(for: razors, category: .razor, prioritizeActive: false)
        XCTAssertEqual(razorSectionsMixed?.flatMap(\.items).map(\.id), sortedRazorsMixed.map(\.id))

        // 刀片按 BladeType（DE < AC < GEM）且有库存优先
        let blades = [
            makeItem(id: "gem", category: .blade, brand: "Personna", model: "GEM PTFE", count: 6, bladeType: .gem, status: .inStock),
            makeItem(id: "deOut", category: .blade, brand: "Feather", model: "DE", count: 25, bladeType: .de, status: .outOfStock),
            makeItem(id: "ac", category: .blade, brand: "Feather", model: "Pro", count: 5, bladeType: .ac, status: .inStock),
            makeItem(id: "deIn", category: .blade, brand: "Astra", model: "SP", count: 3, bladeType: .de, status: .inStock)
        ]
        XCTAssertEqual(
            GearOrdering.sortItems(blades, by: .specType, prioritizeActive: true).map(\.id),
            ["deIn", "ac", "gem", "deOut"]
        )

        // 剃须刷按 BrushMaterial（獾毛 < 人造丝 < 猪鬃）
        let brushes = [
            makeItem(id: "boar", category: .brush, brand: "Semogue", model: "SOC", count: 15, brushMaterial: .boar),
            makeItem(id: "syn", category: .brush, brand: "Simpson", model: "T3", count: 10, brushMaterial: .synthetic),
            makeItem(id: "badger", category: .brush, brand: "Wald", model: "A1", count: 2, brushMaterial: .badger)
        ]
        XCTAssertEqual(
            GearOrdering.sortItems(brushes, by: .specType, prioritizeActive: true).map(\.id),
            ["badger", "syn", "boar"]
        )

        // 剃须碗无结构化类型时 typeSections 返回 nil，sortItems 保持稳定
        let bowls = [
            makeItem(id: "bw1", category: .bowl, brand: "Captain", model: "Copper", count: 3),
            makeItem(id: "bw2", category: .bowl, brand: "Amonatura", model: "Wood", count: 9)
        ]
        XCTAssertNil(GearOrdering.typeSections(for: bowls, category: .bowl, prioritizeActive: true))
        XCTAssertEqual(GearOrdering.sortItems(bowls, by: .specType, prioritizeActive: true).map(\.id), ["bw2", "bw1"])
    }

    func testBrandGroupsHonorSortModeAndSinkAllSoldBrands() {
        let items = [
            makeItem(id: "w1", brand: "Wolfman", model: "WR2", count: 10, lastUsedDate: "2026-11-01", status: .active),
            makeItem(id: "w2", brand: "Wolfman", model: "WR1", count: 4, lastUsedDate: "2026-12-03", status: .active),
            makeItem(id: "w3", brand: "Wolfman", model: "Guerrilla", count: 20, lastUsedDate: "2025-01-01", status: .sold),
            makeItem(id: "b1", brand: "Blackland", model: "Blackbird", count: 8, lastUsedDate: "2025-02-01", status: .active),
            makeItem(id: "a1", brand: "Alpha", model: "Outlaw", count: 99, lastUsedDate: "2026-12-04", status: .sold)
        ]

        // 1. 按使用次数 + 在用优先：全已出品牌 Alpha 沉底；Wolfman 组内已出的 Guerrilla 也沉底
        let byUses = GearOrdering.brandGroups(for: items, by: .usageCount, prioritizeActive: true)
        XCTAssertEqual(byUses.map(\.brand), ["Wolfman", "Blackland", "Alpha"])
        XCTAssertEqual(byUses[0].items.map(\.id), ["w1", "w2", "w3"])

        // 2. 按吃灰最久 + 在用优先：Blackland (2025-02-01) 比 Wolfman 最老在用 (2026-11-01) 更吃灰，Alpha 全已出沉底
        let byNeglected = GearOrdering.brandGroups(for: items, by: .mostNeglected, prioritizeActive: true)
        XCTAssertEqual(byNeglected.map(\.brand), ["Blackland", "Wolfman", "Alpha"])
        XCTAssertEqual(byNeglected[1].items.map(\.id), ["w1", "w2", "w3"])

        // 3. 按最近使用 + 在用优先：Wolfman 组内最新的 WR1 (2026-12-03) 排第一
        let byRecent = GearOrdering.brandGroups(for: items, by: .recentlyUsed, prioritizeActive: true)
        XCTAssertEqual(byRecent.map(\.brand), ["Wolfman", "Blackland", "Alpha"])
        XCTAssertEqual(byRecent[0].items.map(\.id), ["w2", "w1", "w3"])

        // 4. 按名称 A–Z + 关闭在用优先：Alpha < Blackland < Wolfman
        let byNameMixed = GearOrdering.brandGroups(for: items, by: .nameAZ, prioritizeActive: false)
        XCTAssertEqual(byNameMixed.map(\.brand), ["Alpha", "Blackland", "Wolfman"])
        XCTAssertEqual(byNameMixed[2].items.map(\.id), ["w3", "w2", "w1"])
    }

    // MARK: - 合并推荐置顶（同品牌 / 名称相似度）与模糊搜索测试

    func testMergeRecommenderPrioritizesSameBrandSimilarConflictFreeAndCapsAtFive() {
        let source = makeItem(
            id: "src",
            brand: "Wolfman",
            name: "Wolfman WR2",
            model: "WR2",
            count: 1,
            material: "不锈钢"
        )

        let candidates = [
            // 1. 同品牌 + 高相似 + 无材质冲突 -> 必排第一
            makeItem(id: "best", brand: "Wolfman", name: "Wolfman WR2 1.25", model: "WR2 1.25", count: 14, material: "不锈钢"),
            // 2. 同品牌 + 高相似但材质冲突（钛合金 vs 不锈钢）-> 应排在无冲突推荐之后
            makeItem(id: "conflict", brand: "Wolfman", name: "Wolfman WR2 Ti", model: "WR2 Ti", count: 10, material: "钛合金"),
            // 3. 同品牌其他型号（无冲突）
            makeItem(id: "sameBrand1", brand: "Wolfman", name: "Wolfman WR1 0.74", model: "WR1 0.74", count: 9, material: "不锈钢"),
            makeItem(id: "sameBrand2", brand: "Wolfman", name: "Wolfman WR3", model: "WR3", count: 4, material: "不锈钢"),
            makeItem(id: "sameBrand3", brand: "Wolfman", name: "Wolfman WR4", model: "WR4", count: 2, material: "不锈钢"),
            makeItem(id: "sameBrand4", brand: "Wolfman", name: "Wolfman Guerrilla", model: "Guerrilla", count: 6, material: "不锈钢"),
            // 4. 跨品牌高名称相似（无材质冲突）
            makeItem(id: "crossSimilar", brand: "仿刀", name: "仿 WR2 1.25", model: "仿 WR2 1.25", count: 3, material: nil),
            // 5. 完全无关器材
            makeItem(id: "unrelated", brand: "Blackland", name: "Blackland Vector", model: "Vector", count: 25, material: "不锈钢")
        ]

        let recommended = GearMergeTargetRecommender.recommendedTargets(for: source, from: candidates, limit: 5)
        XCTAssertEqual(recommended.count, 5)
        XCTAssertEqual(recommended.first?.id, "best")
        XCTAssertFalse(recommended.contains(where: { $0.id == "unrelated" }))
        // 5 个无冲突同品牌/高相似候选占满 Top 5，冲突项被排挤到推荐后段
        XCTAssertFalse(recommended.contains(where: { $0.id == "conflict" }))

        // buildPlan 在推荐优先模式下，剩余品牌分组不包含已推荐 ID，且无关品牌保留在下方品牌分组中
        let plan = GearMergeTargetRecommender.buildPlan(for: source, from: candidates, query: "", sortMode: .recommended)
        XCTAssertEqual(plan.recommended.count, 5)
        let recIDs = Set(plan.recommended.map(\.id))
        let sectionIDs = Set(plan.brandSections.flatMap(\.items).map(\.id))
        XCTAssertTrue(recIDs.isDisjoint(with: sectionIDs))
        XCTAssertEqual(recIDs.count + sectionIDs.count, candidates.count)
        XCTAssertTrue(sectionIDs.contains("unrelated"))
    }

    func testMergeRecommenderCrossBrandTypoAndGenericBrandGuard() {
        // 拼写错误且未注明品牌的条目，应靠名称相似度置顶正确目标，且绝不因同为「品牌未注明」误匹配无关条目
        let typoSource = makeItem(
            id: "typo",
            brand: "品牌未注明",
            name: "Blackbrid",
            model: "Blackbrid",
            count: 1
        )
        let candidates = [
            makeItem(id: "target", brand: "Blackland", name: "Blackland Blackbird", model: "Blackbird", count: 18),
            makeItem(id: "unbrandedOther", brand: "品牌未注明", name: "某不知名直剃", model: "某不知名直剃", count: 5),
            makeItem(id: "otherBrand", brand: "Karve", name: "Karve Overlander", model: "Overlander", count: 12)
        ]

        let recommended = GearMergeTargetRecommender.recommendedTargets(for: typoSource, from: candidates)
        XCTAssertEqual(recommended.map(\.id), ["target"])
        XCTAssertEqual(recommended.first?.recommendationReason, .similarName)
        XCTAssertGreaterThan(recommended.first?.nameSimilarity ?? 0, 0.6)
    }

    func testMergeRecommenderFuzzyQueryMatchesRawKeysAndSubsequence() {
        let item = makeItem(
            id: "剃须刀|blacklandblackbird",
            brand: "Blackland",
            name: "Blackland Blackbird",
            model: "Blackbird",
            count: 12,
            rawKeys: ["剃须刀|blacklandblackbird", "剃须刀|黑鸟sb"]
        )

        XCTAssertTrue(GearMergeTargetRecommender.matchesQuery(item, query: "黑鸟"))
        XCTAssertTrue(GearMergeTargetRecommender.matchesQuery(item, query: "blackland bird"))
        XCTAssertTrue(GearMergeTargetRecommender.matchesQuery(item, query: "blkb"))
        XCTAssertFalse(GearMergeTargetRecommender.matchesQuery(item, query: "wolfman"))
    }

    // MARK: - 统计页「刀 + 刀片搭配」分级选刀菜单测试

    func testComboRazorMenuBuilderGroupsBrandsFlattensSingletonsSinksInactiveAndSorts() {
        let wr2Ov = GearOverride(brand: "Wolfman", name: "Wolfman WR2 1.25", model: "WR2 1.25", razorType: .de, status: .active)
        let wr1Ov = GearOverride(brand: "Wolfman", name: "Wolfman WR1 0.74", model: "WR1 0.74", razorType: .de, status: .sold)
        let vectorOv = GearOverride(brand: "Blackland", name: "Blackland Vector", model: "Vector", razorType: .seAC, status: .active)
        let soldBrandOv = GearOverride(brand: "Alpha", name: "Alpha Outlaw", model: "Outlaw", razorType: .de, status: .sold)

        let entries = [
            JournalEntry(id: "e1", date: "2026-12-03", fields: [
                JournalField(label: "剃须刀", value: "Wolfman WR2 1.25"),
                JournalField(label: "刀片", value: "Astra SP 1st"),
                JournalField(label: "过程", value: "顺横无痛BBS")
            ]),
            JournalEntry(id: "e2", date: "2026-12-02", fields: [
                JournalField(label: "剃须刀", value: "Wolfman WR2 1.25"),
                JournalField(label: "刀片", value: "Feather 1st"),
                JournalField(label: "过程", value: "顺横微痛DFS")
            ]),
            JournalEntry(id: "e3", date: "2026-12-01", fields: [
                JournalField(label: "剃须刀", value: "Blackland Vector"),
                JournalField(label: "刀片", value: "Feather Pro 1st"),
                JournalField(label: "过程", value: "顺横无痛BBS")
            ]),
            JournalEntry(id: "e4", date: "2026-11-10", fields: [
                JournalField(label: "剃须刀", value: "Wolfman WR1 0.74"),
                JournalField(label: "刀片", value: "Astra SP 1st"),
                JournalField(label: "过程", value: "顺无痛DFS")
            ]),
            JournalEntry(id: "e5", date: "2026-10-01", fields: [
                JournalField(label: "剃须刀", value: "Alpha Outlaw"),
                JournalField(label: "刀片", value: "Astra SP 1st"),
                JournalField(label: "过程", value: "顺无痛BBS")
            ])
        ]
        let db = JournalDatabase(
            entries: entries,
            overrides: [
                "剃须刀|wolfmanwr21.25": wr2Ov,
                "剃须刀|wolfmanwr10.74": wr1Ov,
                "剃须刀|blacklandvector": vectorOv,
                "剃须刀|alphaoutlaw": soldBrandOv
            ]
        )

        let catalog = GearCatalogService.buildSnapshot(from: db, revision: 1)
        let stats = StatisticsEngine.buildSnapshot(database: db, revision: 1, isEnglish: false)

        // 1. 按使用次数：Wolfman(2 active uses, 2把刀) > Blackland(1 active use, 1把刀)；Alpha 全已出归入 inactiveBrandGroups
        let byUses = ComboRazorMenuBuilder.build(
            comboStats: stats.comboStats,
            razorComfortStats: stats.razorComfortStats,
            catalog: catalog,
            sortMode: .uses
        )
        XCTAssertEqual(byUses.activeBrandGroups.map(\.brand), ["Wolfman", "Blackland"])
        XCTAssertEqual(byUses.inactiveBrandGroups.map(\.brand), ["Alpha"])
        XCTAssertEqual(byUses.activeBrandGroups[0].options.map(\.modelLabel), ["WR2 1.25", "WR1 0.74"])
        XCTAssertEqual(byUses.activeBrandGroups[0].options[0].comboUses, 2)
        XCTAssertEqual(byUses.activeBrandGroups[1].options.count, 1) // 单把刀品牌在 UI 中直出为一级 Button

        // 最近用过 Top 5 按最近使用日期降序
        XCTAssertEqual(byUses.recentTop5.map(\.modelLabel), ["WR2 1.25", "Vector", "WR1 0.74", "Outlaw"])

        // 2. 按无痛率：Blackland Vector (100%) > Wolfman WR2 (50%)
        let byPainless = ComboRazorMenuBuilder.build(
            comboStats: stats.comboStats,
            razorComfortStats: stats.razorComfortStats,
            catalog: catalog,
            sortMode: .painlessRate
        )
        XCTAssertEqual(byPainless.activeBrandGroups.map(\.brand), ["Blackland", "Wolfman"])

        // 3. 按刀型：Wolfman (DE) 在 Blackland (SE·AC) 之前
        let byType = ComboRazorMenuBuilder.build(
            comboStats: stats.comboStats,
            razorComfortStats: stats.razorComfortStats,
            catalog: catalog,
            sortMode: .razorType
        )
        XCTAssertEqual(byType.activeBrandGroups.map(\.brand), ["Wolfman", "Blackland"])
    }
}
