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

    // MARK: - 2. 分享图画廊布局、等比预览和导出

    func testShareCardGalleryKeepsSixGearItemsAndPhotoInFixedCanvas() throws {
        let rows = [
            SOTDShareGearRow(id: "razor", category: .razor, slotLabel: "剃须刀", primaryName: "BR-1", secondarySpecs: "1.20 · 不锈钢", brand: "Blutt"),
            SOTDShareGearRow(id: "blade", category: .blade, slotLabel: "刀片", primaryName: "Silver Blue", secondarySpecs: "第 1 次", brand: "Gillette"),
            SOTDShareGearRow(id: "brush", category: .brush, slotLabel: "剃须刷", primaryName: "老毛 20", secondarySpecs: "", brand: "Frank Shaving"),
            SOTDShareGearRow(id: "soap", category: .soap, slotLabel: "剃须皂", primaryName: "Almond Leather", secondarySpecs: "", brand: "House of Mammoth"),
            SOTDShareGearRow(id: "pre", category: .preShave, slotLabel: "须前", primaryName: "橙花", secondarySpecs: "", brand: "HLS"),
            SOTDShareGearRow(id: "after", category: .afterShave, slotLabel: "须后", primaryName: "须后水", secondarySpecs: "", brand: "TwoFace")
        ]
        let payload = makeSharePayload(rows: rows, note: "私人备注内容默认隐藏")
        var options = SOTDShareCardOptions()
        options.aspect = .xiaohongshu3x4

        for photoSize in [CGSize(width: 1600, height: 900), CGSize(width: 900, height: 1200), CGSize(width: 1000, height: 1000)] {
            let plan = SOTDShareCardLayoutPlanner.plan(payload: payload, photoPixelSize: photoSize, options: options)
            XCTAssertEqual(plan.photoPlacement, .topBanner(width: 540, height: 400))
            XCTAssertEqual(plan.canvasSize, CGSize(width: 540, height: 720))
            XCTAssertEqual(plan.visibleGearRows, rows)
            XCTAssertEqual(plan.degradationTier, .none)
            XCTAssertNil(plan.displayedNote)
            XCTAssertLessThanOrEqual(plan.measuredContentHeight, 720)
        }

        let narrow = SOTDShareSheet.previewSize(for: CGSize(width: 540, height: 720), in: CGSize(width: 420, height: 680))
        XCTAssertEqual(narrow.width, 364, accuracy: 0.001)
        XCTAssertEqual(narrow.height, 364 * 4 / 3, accuracy: 0.001)
        let short = SOTDShareSheet.previewSize(for: CGSize(width: 540, height: 720), in: CGSize(width: 700, height: 500))
        XCTAssertEqual(short.width, 333, accuracy: 0.001)
        XCTAssertEqual(short.height, 444, accuracy: 0.001)

        let sample = try makeCGImage(width: 800, height: 500)
        for theme in SOTDShareTheme.allCases {
            options.theme = theme
            let rendered = try XCTUnwrap(SOTDShareCardRenderer.render(payload: payload, photoImage: sample, options: options))
            XCTAssertEqual(rendered.pixelWidth, 1080)
            XCTAssertEqual(rendered.pixelHeight, 1440)
            XCTAssertFalse(rendered.pngData.isEmpty)
        }

        options.forceTextOnly = true
        options.includeFreeNote = true
        let textOnly = SOTDShareCardLayoutPlanner.plan(payload: payload, photoPixelSize: CGSize(width: 900, height: 1200), options: options)
        XCTAssertEqual(textOnly.photoPlacement, .none)
        XCTAssertEqual(textOnly.displayedNote, payload.freeNote)
    }

    func testDenseShareCardKeepsPhotoHeightAndCoreSpecsWhenFoldingGear() {
        let rows = (1...14).map { index in
            SOTDShareGearRow(id: "razor-\(index)", category: .razor, slotLabel: "剃须刀 \(index)",
                             primaryName: "Polished Stainless Steel Limited Edition Long Handle Razor",
                             secondarySpecs: "1.05 mm · 不锈钢", brand: "Wolfman")
        }
        let payload = makeSharePayload(rows: rows, note: String(repeating: "泡沫绵密顺滑，顺逆补衔接极佳。", count: 20))
        let photoSize = CGSize(width: 900, height: 1200)
        var options = SOTDShareCardOptions()
        options.aspect = .xiaohongshu3x4
        options.includeFreeNote = true

        let fixedPlan = SOTDShareCardLayoutPlanner.plan(payload: payload, photoPixelSize: photoSize, options: options)
        XCTAssertEqual(fixedPlan.photoPlacement, .topBanner(width: 540, height: 400))
        XCTAssertEqual(fixedPlan.degradationTier, .foldOverflowGear)
        XCTAssertGreaterThanOrEqual(fixedPlan.visibleGearRows.count, 6)
        XCTAssertEqual(fixedPlan.visibleGearRows, Array(rows.prefix(fixedPlan.visibleGearRows.count)))
        XCTAssertEqual(fixedPlan.visibleGearRows.count + fixedPlan.foldedGearCount, rows.count)
        XCTAssertTrue(fixedPlan.noteWasTruncated)
        XCTAssertLessThanOrEqual(fixedPlan.measuredContentHeight, 720)

        options.aspect = .autoFit
        let fullPlan = SOTDShareCardLayoutPlanner.plan(payload: payload, photoPixelSize: photoSize, options: options)
        XCTAssertEqual(fullPlan.photoPlacement, .topBanner(width: 600, height: 800))
        XCTAssertEqual(fullPlan.degradationTier, .none)
        XCTAssertEqual(fullPlan.visibleGearRows, rows)
        XCTAssertNil(fullPlan.nameLineLimit)
        XCTAssertEqual(fullPlan.displayedNote, payload.freeNote)
    }

    private func makeSharePayload(rows: [SOTDShareGearRow], note: String) -> SOTDShareCardPayload {
        SOTDShareCardPayload(
            entryID: "gallery",
            date: "2026-12-02",
            intervalText: "隔日",
            resultText: "BBS",
            resultIsBBS: true,
            irritationText: "无痛",
            gearRows: rows,
            prepSummary: "脸起 · 浴后 · 明矾",
            passesSummary: "顺刮 / 逆刮 / 补刀",
            freeNote: note
        )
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
