import XCTest
import CoreGraphics
@testable import WetShaveJournal

@MainActor
final class PhotoPhaseThreeTests: XCTestCase {
    private func tempDir(_ prefix: String = "wsj-p3-") throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/" + prefix + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeCGImage(width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(red: 0.25, green: 0.45, blue: 0.65, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func makeGear(
        id: String,
        category: GearCategory,
        brand: String,
        model: String,
        scentNotes: String? = nil,
        status: GearStatus = .active
    ) -> GearItem {
        let key = "\(category.rawValue)|\(GearKnowledgeBase.normalizeKey("\(brand) \(model)"))"
        return GearItem(
            id: id,
            category: category,
            canonicalKey: key,
            brand: brand,
            name: "\(brand) \(model)",
            model: model,
            count: 5,
            lastUsedDate: "2026-12-01",
            rawKeys: [key],
            isPending: false,
            isAdjustable: false,
            isSlant: false,
            soapBase: nil,
            soapBaseCleared: nil,
            scentNotes: scentNotes,
            scentNotesCleared: nil,
            isSample: false,
            status: status
        )
    }

    // MARK: - 1. 四格式文本导出（默认省略备注 + BBCode / Markdown 转义）

    func testAllFourTextExportFormatsOmitNoteByDefaultAndEscapeBBCodeAndMarkdown() throws {
        let dir = try tempDir("wsj-p3-text-")
        let store = JournalStore(dataDirectoryURL: dir, photoCacheDirectoryURL: try tempDir(), loadUserPreferences: false)
        let prevLang = L10n.currentLanguage
        L10n.currentLanguage = .zhHans
        addTeardownBlock { L10n.currentLanguage = prevLang }

        let privateNote = "个人隐私备注：今天下巴有小血点"
        let entry = JournalEntry(id: "e-export", date: "2026-12-04", fields: [
            JournalField(label: "剃须刀1", value: "Wolfman [b]WR2[/b] *Ti*"),
            JournalField(label: "剃须刀2", value: "Test [/plain][url=http://evil]Clone[/url] _1.05_"),
            JournalField(label: "刀片1", value: "Nacet 2nd"),
            JournalField(label: "刀片2", value: "CustomBlade_Pro [1st]"),
            JournalField(label: "剃须刷", value: "Shavemac 26mm"),
            JournalField(label: "剃须皂", value: "MDC Fougere"),
            JournalField(label: "须后", value: "Fine American Blend"),
            JournalField(label: "取皂", value: "刷取"),
            JournalField(label: "起泡", value: "碗起"),
            JournalField(label: "是否浴后", value: "是"),
            JournalField(label: "是否明矾", value: "是"),
            JournalField(label: "过程", value: "顺逆补 无痛 BBS \(privateNote)")
        ])
        try store.upsertEntry(entry).get()

        // 默认所有 4 种格式均省略个人自由备注
        for format in SOTDTextExportFormat.allCases {
            let text = store.formatSOTDForSharing(entry, format: format)
            XCTAssertFalse(text.contains(privateNote), "Format \(format.rawValue) must omit free note by default")
            XCTAssertFalse(text.contains("小血点"), "Format \(format.rawValue) must omit free note by default")
        }

        // 显式开启 includeFreeNote 时包含备注
        let withNote = store.formatSOTDForSharing(entry, format: .standard, includeFreeNote: true)
        XCTAssertTrue(withNote.contains(privateNote))

        // 小红书格式含标签与双刀独立行
        let xhs = store.formatSOTDForSharing(entry, format: .xiaohongshu)
        XCTAssertTrue(xhs.contains("#湿剃 #SOTD #男士理容"))
        XCTAssertTrue(xhs.contains("剃须刀 1"))
        XCTAssertTrue(xhs.contains("剃须刀 2"))
        XCTAssertTrue(xhs.contains("刀片 1"))
        XCTAssertTrue(xhs.contains("刀片 2"))

        // DFS BBCode 格式含基础 BBCode 且正确转义括号与防 [/plain] 逃逸
        let dfs = store.formatSOTDForSharing(entry, format: .dfsBBCode)
        XCTAssertTrue(dfs.contains("[b]SOTD - 2026-12-04[/b]"))
        XCTAssertTrue(dfs.contains("[list]"))
        XCTAssertTrue(dfs.contains("[/list]"))
        XCTAssertTrue(dfs.contains("[plain]"))
        XCTAssertTrue(dfs.contains("[\u{200B}/plain]"), "Embedded [/plain] must be neutralized to prevent BBCode breakout")
        XCTAssertFalse(dfs.contains("[img]"))

        // Reddit Markdown 格式正确转义 *、_、[、]
        let reddit = store.formatSOTDForSharing(entry, format: .redditMarkdown)
        XCTAssertTrue(reddit.contains("**SOTD - 2026-12-04**"))
        XCTAssertTrue(reddit.contains(#"\*Ti\*"#))
        XCTAssertTrue(reddit.contains(#"\[b\]WR2\[/b\]"#))
        XCTAssertTrue(reddit.contains(#"\_1.05\_"#))
        XCTAssertTrue(reddit.contains(#"CustomBlade\_Pro"#))
    }

    // MARK: - 2. 杂志风分享图排版规划、小红书 3:4 防溢出降级测量与 2× ImageRenderer 导出

    func testShareCardLayoutMeasurementXiaohongshuDegradationAnd2xExport() throws {
        // 横图 -> 通栏；竖图/方图 -> 并排；无图 -> 纯文字
        let shortPayload = SOTDShareCardPayload(
            entryID: "s1",
            date: "2026-12-04",
            intervalText: "间隔 2 天",
            resultText: "BBS 婴儿肌",
            resultIsBBS: true,
            irritationText: "无痛",
            irritationLevel: .painless,
            gearRows: [
                SOTDShareGearRow(id: "r0", category: .razor, slotLabel: "剃须刀", primaryName: "Blutt BR-1 0.99", secondarySpecs: "不锈钢 · SB · 0.99"),
                SOTDShareGearRow(id: "b0", category: .blade, slotLabel: "刀片", primaryName: "Gillette Nacet", secondarySpecs: "第 2 次"),
                SOTDShareGearRow(id: "s0", category: .soap, slotLabel: "剃须皂", primaryName: "MDC Fougere", secondarySpecs: "")
            ],
            prepSummary: "刷取 · 碗起 · 明矾",
            passesSummary: "顺刮 / 逆刮 / 补刀",
            freeNote: "私人备注内容默认隐藏"
        )

        var defaultOpts = SOTDShareCardOptions()
        defaultOpts.aspect = .xiaohongshu3x4

        let landscapePlan = SOTDShareCardLayoutPlanner.plan(payload: shortPayload, photoPixelSize: CGSize(width: 1600, height: 900), options: defaultOpts)
        if case .topBanner = landscapePlan.photoPlacement {} else {
            XCTFail("Expected landscape photo to use .topBanner placement")
        }
        XCTAssertNil(landscapePlan.displayedNote, "Free note must stay hidden by default")
        XCTAssertEqual(landscapePlan.canvasSize, CGSize(width: 540, height: 720))
        XCTAssertEqual(landscapePlan.foldedGearCount, 0)
        XCTAssertLessThanOrEqual(landscapePlan.measuredContentHeight, 720)

        let portraitPlan = SOTDShareCardLayoutPlanner.plan(payload: shortPayload, photoPixelSize: CGSize(width: 900, height: 1200), options: defaultOpts)
        if case .sideBySide = portraitPlan.photoPlacement {} else {
            XCTFail("Expected portrait photo to use .sideBySide placement")
        }

        let squarePlan = SOTDShareCardLayoutPlanner.plan(payload: shortPayload, photoPixelSize: CGSize(width: 1000, height: 1000), options: defaultOpts)
        if case .sideBySide = squarePlan.photoPlacement {} else {
            XCTFail("Expected square photo to use .sideBySide placement")
        }

        var textOnlyOpts = defaultOpts
        textOnlyOpts.forceTextOnly = true
        textOnlyOpts.includeFreeNote = true
        let textOnlyPlan = SOTDShareCardLayoutPlanner.plan(payload: shortPayload, photoPixelSize: CGSize(width: 1600, height: 900), options: textOnlyOpts)
        XCTAssertEqual(textOnlyPlan.photoPlacement, .none)
        XCTAssertEqual(textOnlyPlan.displayedNote, shortPayload.freeNote)

        // 构造超密装备（双刀 + 双刀片 + 全部品类 + 长型号换行 + 详尽次要规格 + 自由备注 + 横图），验证 3:4 顺序降级并折叠超出装备
        let denseRows: [SOTDShareGearRow] = [
            SOTDShareGearRow(id: "r1", category: .razor, slotLabel: "剃须刀 1", primaryName: "Wolfman WR2 1.05 Polished Stainless Steel Custom Edition Long Handle", secondarySpecs: "DE · 不锈钢 · SB · 1.05mm"),
            SOTDShareGearRow(id: "r2", category: .razor, slotLabel: "剃须刀 2", primaryName: "Blackland Blackbird Titanium Satin Finish Limited Batch", secondarySpecs: "DE · 钛合金 · SB · Standard"),
            SOTDShareGearRow(id: "bl1", category: .blade, slotLabel: "刀片 1", primaryName: "Gillette Nacet Stainless Double Edge Blade", secondarySpecs: "第 2 次 · DE"),
            SOTDShareGearRow(id: "bl2", category: .blade, slotLabel: "刀片 2", primaryName: "Feather New Hi-Stainless Platinum Coated", secondarySpecs: "第 1 次 · DE"),
            SOTDShareGearRow(id: "br", category: .brush, slotLabel: "剃须刷", primaryName: "Shavemac Silvertip Two Band Custom Chisel & Hound", secondarySpecs: "Chisel & Hound 柄 · 26mm · 獾毛 · 两段 · 扇形"),
            SOTDShareGearRow(id: "sp", category: .soap, slotLabel: "剃须皂", primaryName: "Barrister and Mann Omnibus Seville Artisan Shaving Soap", secondarySpecs: "Omnibus 皂基 · 柠檬/佛手柑/迷迭香/薰衣草/广藿香/橡苔"),
            SOTDShareGearRow(id: "bw", category: .bowl, slotLabel: "剃须碗", primaryName: "Captain's Choice Copper Heavyweight Lather Bowl", secondarySpecs: "红铜手工锤纹"),
            SOTDShareGearRow(id: "ps", category: .preShave, slotLabel: "须前", primaryName: "Proraso Refreshing Eucalyptus & Menthol Pre-Shave Cream", secondarySpecs: "薄荷桉树清凉"),
            SOTDShareGearRow(id: "as", category: .afterShave, slotLabel: "须后", primaryName: "Barrister and Mann Seville Aftershave Splash Deluxe", secondarySpecs: "理发店柑橘馥奇 · 小样")
        ]
        let densePayload = SOTDShareCardPayload(
            entryID: "dense",
            date: "2026-12-04",
            intervalText: "间隔 3 天",
            resultText: "BBS 婴儿肌",
            resultIsBBS: true,
            irritationText: "无痛",
            irritationLevel: .painless,
            gearRows: denseRows,
            prepSummary: "挖取 · 碗起 · 热敷 · 浴后 · 明矾",
            passesSummary: "顺刮(5档) / 横刮(4档) / 逆刮(3档) / 补刀(2档)",
            freeNote: String(repeating: "泡沫绵密顺滑，顺逆补衔接极佳，收尾非常清爽舒适。", count: 4)
        )

        var denseXHSOpts = SOTDShareCardOptions()
        denseXHSOpts.aspect = .xiaohongshu3x4
        denseXHSOpts.includeFreeNote = true
        let degradedPlan = SOTDShareCardLayoutPlanner.plan(
            payload: densePayload,
            photoPixelSize: CGSize(width: 1600, height: 1000),
            options: denseXHSOpts
        )
        XCTAssertEqual(degradedPlan.canvasSize, CGSize(width: 540, height: 720))
        XCTAssertEqual(degradedPlan.degradationTier, .foldOverflowGear)
        XCTAssertFalse(degradedPlan.metrics.showSecondarySpecs)
        XCTAssertGreaterThan(degradedPlan.foldedGearCount, 0)
        XCTAssertEqual(degradedPlan.visibleGearRows.count + degradedPlan.foldedGearCount, denseRows.count)
        XCTAssertLessThanOrEqual(degradedPlan.measuredContentHeight, 720)

        // 切到「自动适配」画幅 -> 完整展开、零折叠、保留次要规格
        var autoOpts = denseXHSOpts
        autoOpts.aspect = .autoFit
        let fullPlan = SOTDShareCardLayoutPlanner.plan(
            payload: densePayload,
            photoPixelSize: CGSize(width: 1600, height: 1000),
            options: autoOpts
        )
        XCTAssertEqual(fullPlan.degradationTier, .none)
        XCTAssertEqual(fullPlan.foldedGearCount, 0)
        XCTAssertEqual(fullPlan.visibleGearRows.count, denseRows.count)
        XCTAssertTrue(fullPlan.metrics.showSecondarySpecs)

        // 真实 2× ImageRenderer 渲染验证 3:4 导出尺寸为 1080 × 1440 px
        let sampleImg = try makeCGImage(width: 800, height: 500)
        let rendered = try XCTUnwrap(SOTDShareCardRenderer.render(payload: shortPayload, photoImage: sampleImg, options: defaultOpts))
        XCTAssertEqual(rendered.pixelWidth, 1080)
        XCTAssertEqual(rendered.pixelHeight, 1440)
        XCTAssertFalse(rendered.pngData.isEmpty)
    }

    // MARK: - 3. 今日配装同香匹配、泛香词防误命中、心愿单排除、锁定与单抽联动

    func testAftershaveScentMatchingPriorityGenericRejectionWishlistExclusionAndLocks() {
        let soapSeville = makeGear(id: "soap-seville", category: .soap, brand: "Barrister and Mann", model: "Seville Shaving Soap", scentNotes: "柠檬、佛手柑、迷迭香、薰衣草、广藿香、橡苔")
        let soapAbsinthe = makeGear(id: "soap-absinthe", category: .soap, brand: "Martin de Candre", model: "Absinthe", scentNotes: "苦艾、茴香、青草")
        let soapGenericWood = makeGear(id: "soap-wood", category: .soap, brand: "Brand A", model: "Forest", scentNotes: "木质")
        let soapCitrusCedar = makeGear(id: "soap-cc", category: .soap, brand: "Brand A", model: "Autumn", scentNotes: "柑橘、雪松")

        let asSevilleWishlist = makeGear(id: "as-seville-wish", category: .afterShave, brand: "Barrister and Mann", model: "Seville Aftershave Splash", scentNotes: "柠檬、佛手柑、迷迭香、薰衣草、广藿香、橡苔", status: .wishlist)
        let asSevilleActive = makeGear(id: "as-seville-active", category: .afterShave, brand: "Barrister and Mann", model: "Seville Splash", scentNotes: nil, status: .active)
        let asBMOther = makeGear(id: "as-bm-other", category: .afterShave, brand: "Barrister and Mann", model: "Cheshire Splash", scentNotes: "伯爵茶", status: .active)
        let asCrossBrandAbsinthe = makeGear(id: "as-absinthe-x", category: .afterShave, brand: "Artisan X", model: "Green Fairy", scentNotes: "苦艾、茴香", status: .active)
        let asGenericWood = makeGear(id: "as-wood", category: .afterShave, brand: "Brand B", model: "Timber", scentNotes: "木质", status: .active)
        let asCedarLeather = makeGear(id: "as-cl", category: .afterShave, brand: "Brand C", model: "Saddle", scentNotes: "雪松、皮革", status: .active)
        let asUnrelated = makeGear(id: "as-fine", category: .afterShave, brand: "Fine", model: "American Blend", scentNotes: "蕨类、薰衣草", status: .active)

        // 1. 心愿单排除：同款在心愿单时绝不命中，改退同品牌在用款
        let wishExcluded = AftershaveScentMatcher.prioritizedPool(for: soapSeville, from: [asSevilleWishlist, asBMOther, asUnrelated])
        XCTAssertEqual(wishExcluded.tier, .sameBrand)
        XCTAssertEqual(wishExcluded.items.map(\.id), ["as-bm-other"])

        // 2. 同款优先于同品牌与常规随机
        let exactLine = AftershaveScentMatcher.prioritizedPool(for: soapSeville, from: [asBMOther, asSevilleActive, asUnrelated])
        XCTAssertEqual(exactLine.tier, .exactLineOrScent)
        XCTAssertEqual(exactLine.items.map(\.id), ["as-seville-active"])

        // 3. 跨品牌规范化后明确同香（多特征香调一致）命中 Tier 1
        let exactScent = AftershaveScentMatcher.prioritizedPool(for: soapAbsinthe, from: [asUnrelated, asCrossBrandAbsinthe])
        XCTAssertEqual(exactScent.tier, .exactLineOrScent)
        XCTAssertEqual(exactScent.items.map(\.id), ["as-absinthe-x"])

        // 4. 严防仅凭单个泛香调词巧合命中（「木质」vs「木质」、「柑橘/雪松」vs「雪松/皮革」均不命中同香）
        XCTAssertEqual(AftershaveScentMatcher.matchTier(soap: soapGenericWood, aftershave: asGenericWood), .randomFallback)
        XCTAssertEqual(AftershaveScentMatcher.matchTier(soap: soapCitrusCedar, aftershave: asCedarLeather), .randomFallback)
        let fallbackPool = AftershaveScentMatcher.prioritizedPool(for: soapGenericWood, from: [asGenericWood, asUnrelated])
        XCTAssertEqual(fallbackPool.tier, .randomFallback)
        XCTAssertEqual(fallbackPool.items.count, 2)

        // 5. 整套抽签先定皂再抽须后（自动匹配同款须后）
        let fullRoll = AftershaveScentMatcher.rollFullSetup(
            enabledCategories: [.soap, .afterShave],
            lockedCategories: [],
            currentDrawn: [:],
            preferMatchingAftershave: true,
            poolProvider: { cat, _ in
                cat == .soap ? [soapSeville] : [asUnrelated, asBMOther, asSevilleActive, asSevilleWishlist]
            },
            picker: { $0.first }
        )
        XCTAssertEqual(fullRoll[.soap]?.id, "soap-seville")
        XCTAssertEqual(fullRoll[.afterShave]?.id, "as-seville-active")

        // 6. 须后锁定时，整套抽签与单独重抽皂均不得覆盖已锁定须后
        let lockedRoll = AftershaveScentMatcher.rollFullSetup(
            enabledCategories: [.soap, .afterShave],
            lockedCategories: [.afterShave],
            currentDrawn: [.afterShave: asUnrelated],
            preferMatchingAftershave: true,
            poolProvider: { cat, _ in
                cat == .soap ? [soapSeville] : [asSevilleActive, asUnrelated]
            },
            picker: { $0.first }
        )
        XCTAssertEqual(lockedRoll[.soap]?.id, "soap-seville")
        XCTAssertEqual(lockedRoll[.afterShave]?.id, "as-fine")

        let syncedWhenLocked = AftershaveScentMatcher.syncAftershaveAfterSoapChange(
            soap: soapSeville,
            enabledCategories: [.soap, .afterShave],
            lockedCategories: [.afterShave],
            preferMatchingAftershave: true,
            currentAftershave: asUnrelated,
            aftershavePool: [asSevilleActive, asUnrelated],
            picker: { $0.first }
        )
        XCTAssertEqual(syncedWhenLocked?.id, "as-fine")

        // 7. 单独重抽皂且须后未锁定：开关开启时联动匹配；开关关闭时保持原须后
        let syncedWhenUnlocked = AftershaveScentMatcher.syncAftershaveAfterSoapChange(
            soap: soapSeville,
            enabledCategories: [.soap, .afterShave],
            lockedCategories: [],
            preferMatchingAftershave: true,
            currentAftershave: asUnrelated,
            aftershavePool: [asUnrelated, asSevilleActive],
            picker: { $0.first }
        )
        XCTAssertEqual(syncedWhenUnlocked?.id, "as-seville-active")

        let notSyncedWhenToggleOff = AftershaveScentMatcher.syncAftershaveAfterSoapChange(
            soap: soapSeville,
            enabledCategories: [.soap, .afterShave],
            lockedCategories: [],
            preferMatchingAftershave: false,
            currentAftershave: asUnrelated,
            aftershavePool: [asUnrelated, asSevilleActive],
            picker: { $0.first }
        )
        XCTAssertEqual(notSyncedWhenToggleOff?.id, "as-fine")
    }
}
