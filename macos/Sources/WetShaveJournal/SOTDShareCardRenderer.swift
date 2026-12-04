import SwiftUI
import AppKit

// MARK: - 统一 4 格式 SOTD 文本导出类型与转义工具

enum SOTDTextExportFormat: String, CaseIterable, Identifiable {
    case standard
    case xiaohongshu
    case dfsBBCode
    case redditMarkdown

    var id: String { rawValue }

    var menuTitle: String {
        switch self {
        case .standard: return L10n.t("复制 SOTD", "Copy SOTD")
        case .xiaohongshu: return L10n.t("复制小红书文案", "Copy Xiaohongshu Post")
        case .dfsBBCode: return L10n.t("复制 DFS (BBCode)", "Copy DFS (BBCode)")
        case .redditMarkdown: return L10n.t("复制 Reddit (Markdown)", "Copy Reddit (Markdown)")
        }
    }

    var copiedToast: String {
        switch self {
        case .standard: return L10n.t("已复制 SOTD 到剪贴板", "SOTD copied to clipboard")
        case .xiaohongshu: return L10n.t("已复制小红书文案到剪贴板", "Xiaohongshu post copied to clipboard")
        case .dfsBBCode: return L10n.t("已复制 DFS (BBCode) 到剪贴板", "DFS BBCode copied to clipboard")
        case .redditMarkdown: return L10n.t("已复制 Reddit (Markdown) 到剪贴板", "Reddit Markdown copied to clipboard")
        }
    }
}

enum SOTDTextEscaper {
    private static let closingPlainRegex = try! NSRegularExpression(pattern: #"\[/plain\]"#, options: [.caseInsensitive])

    private static func flattenSingleLine(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// BBCode 转义：仅在用户输入含 `[` 或 `]` 时包裹 `[plain]...[/plain]`，并对内嵌 `[/plain]` 断词防逃逸
    static func escapeBBCode(_ raw: String) -> String {
        let single = flattenSingleLine(raw)
        guard single.contains("[") || single.contains("]") else { return single }
        let range = NSRange(single.startIndex..., in: single)
        let neutralized = closingPlainRegex.stringByReplacingMatches(
            in: single,
            range: range,
            withTemplate: "[\u{200B}/plain]"
        )
        return "[plain]\(neutralized)[/plain]"
    }

    /// Reddit 桌面 Markdown 编辑器转义：转义反斜杠与常用内联/块级控制字符
    static func escapeMarkdown(_ raw: String) -> String {
        let single = flattenSingleLine(raw)
        let specials: Set<Character> = ["\\", "*", "_", "`", "[", "]", "~", "|", "<", ">", "#"]
        var out = ""
        out.reserveCapacity(single.count + 8)
        for ch in single {
            if specials.contains(ch) {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }
}

// MARK: - 杂志风 SOTD 分享图配置与载荷模型

enum SOTDShareTheme: String, CaseIterable, Identifiable, Hashable {
    case lightPaper
    case darkFilm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lightPaper: return L10n.t("浅色纸感", "Light Paper")
        case .darkFilm: return L10n.t("暗色胶片", "Dark Film")
        }
    }
}

enum SOTDShareAspect: String, CaseIterable, Identifiable, Hashable {
    case autoFit
    case xiaohongshu3x4

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoFit: return L10n.t("自动适配", "Auto Fit")
        case .xiaohongshu3x4: return L10n.t("小红书 3:4", "3:4 Vertical")
        }
    }
}

struct SOTDShareCardOptions: Hashable {
    var theme: SOTDShareTheme = .lightPaper
    var aspect: SOTDShareAspect = .autoFit
    /// 统一隐私默认：隐藏个人自由备注，勾选后实时反映
    var includeFreeNote: Bool = false
    /// 可选显示刮剃间隔
    var includeShaveInterval: Bool = true
    var selectedPhotoHash: String? = nil
    var forceTextOnly: Bool = false
}

struct SOTDShareGearRow: Identifiable, Equatable, Hashable {
    let id: String
    let category: GearCategory
    let slotLabel: String
    let primaryName: String
    let secondarySpecs: String
}

struct SOTDShareCardPayload: Equatable {
    let entryID: String
    let date: String
    let intervalText: String?
    let resultText: String?
    let resultIsBBS: Bool
    let irritationText: String?
    let irritationLevel: IrritationLevel?
    let gearRows: [SOTDShareGearRow]
    let prepSummary: String
    let passesSummary: String
    let freeNote: String

    @MainActor
    static func make(from entry: JournalEntry, store: JournalStore) -> SOTDShareCardPayload {
        let isEn = L10n.isEnglish
        let proc = store.parsedProcess(for: entry)
        let interval = store.statisticsSnapshot.intervalByEntryID[entry.id]?.label(isEnglish: isEn)

        func makeRow(category: GearCategory, raw: String, idx: Int, total: Int) -> SOTDShareGearRow {
            let (_, ov) = store.resolveGear(category: category, rawValue: raw)
            let brandText = L10n.brandDisplay(ov.brand)
            let model = ov.displayModel
            let isGenericBrand = ov.brand.isEmpty || ov.brand == "品牌未注明" || ov.brand == "无品牌" || ov.brand == "仿刀"
            let primaryName = (isGenericBrand || model.lowercased().hasPrefix(brandText.lowercased()))
                ? model
                : "\(brandText) \(model)"

            var extras: [String] = []
            switch category {
            case .razor:
                extras.append(contentsOf: GearSpecFormatter.specTags(category: .razor, override: ov))
            case .blade:
                let parsed = GearKnowledgeBase.parseBladeUsage(raw)
                if let u = parsed.useCount {
                    extras.append(isEn ? L10n.ordinal(u) : "第 \(u) 次")
                }
            case .brush:
                if let hb = ov.handleBrand, !hb.isEmpty { extras.append(L10n.handleTag(hb)) }
                if let ks = ov.knotSize, !ks.isEmpty { extras.append(ks) }
                extras.append(contentsOf: GearSpecFormatter.specTags(category: .brush, override: ov))
            case .soap, .afterShave:
                if ov.isSample == true { extras.append(L10n.t("小样", "Sample")) }
                extras.append(contentsOf: GearSpecFormatter.specTags(category: category, override: ov))
            default:
                break
            }

            let baseLabel = category.singularName
            let slotLabel = total > 1 ? "\(baseLabel) \(idx + 1)" : baseLabel
            return SOTDShareGearRow(
                id: "\(category.rawValue)-\(idx)",
                category: category,
                slotLabel: slotLabel,
                primaryName: primaryName,
                secondarySpecs: extras.joined(separator: " · ")
            )
        }

        var rows: [SOTDShareGearRow] = []
        let razors = entry.fieldValues(matching: ["剃须刀"])
        for (i, r) in razors.enumerated() {
            rows.append(makeRow(category: .razor, raw: r, idx: i, total: razors.count))
        }
        let blades = entry.fieldValues(matching: ["刀片"])
        for (i, b) in blades.enumerated() {
            rows.append(makeRow(category: .blade, raw: b, idx: i, total: blades.count))
        }
        if !entry.brush.isEmpty { rows.append(makeRow(category: .brush, raw: entry.brush, idx: 0, total: 1)) }
        if !entry.soap.isEmpty { rows.append(makeRow(category: .soap, raw: entry.soap, idx: 0, total: 1)) }
        if !entry.bowl.isEmpty { rows.append(makeRow(category: .bowl, raw: entry.bowl, idx: 0, total: 1)) }
        if !entry.preShave.isEmpty && entry.preShave != "无" { rows.append(makeRow(category: .preShave, raw: entry.preShave, idx: 0, total: 1)) }
        if !entry.afterShave.isEmpty && entry.afterShave != "无" { rows.append(makeRow(category: .afterShave, raw: entry.afterShave, idx: 0, total: 1)) }

        var prepParts: [String] = []
        if !entry.loadingMethod.isEmpty { prepParts.append(L10n.loadingDisplay(entry.loadingMethod)) }
        if !entry.pureLatheringMethod.isEmpty { prepParts.append(L10n.latheringDisplay(entry.pureLatheringMethod)) }
        if entry.hotTowel { prepParts.append(L10n.t("热敷", "Hot Towel")) }
        if entry.afterShower.hasPrefix("是") { prepParts.append(L10n.t("浴后", "Post-Shower")) }
        if entry.alum.hasPrefix("是") { prepParts.append(L10n.t("明矾", "Alum")) }

        let passesStr = proc.passes.map { step in
            if step.setting.isEmpty { return step.pass.displayName }
            return isEn ? "\(step.pass.displayName) (#\(step.setting))" : "\(step.pass.displayName)(\(step.setting)档)"
        }.joined(separator: isEn ? " · " : " / ")

        return SOTDShareCardPayload(
            entryID: entry.id,
            date: entry.date,
            intervalText: interval,
            resultText: proc.result?.fullDescription,
            resultIsBBS: proc.result == .bbs,
            irritationText: proc.irritation?.displayName,
            irritationLevel: proc.irritation,
            gearRows: rows,
            prepSummary: prepParts.joined(separator: " · "),
            passesSummary: passesStr,
            freeNote: proc.note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

// MARK: - 精确字体测量与小红书 3:4 顺序防溢出降级规划器

enum SOTDSharePhotoPlacement: Equatable {
    case none
    case topBanner(width: CGFloat, height: CGFloat)
    case sideBySide(photoWidth: CGFloat, photoHeight: CGFloat, gearColumnWidth: CGFloat)
}

enum SOTDShareDegradationTier: Int, Equatable, Comparable {
    case none = 0
    case compactSpacingAndPhoto = 1
    case omitSecondarySpecs = 2
    case foldOverflowGear = 3

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct SOTDShareCardMetrics: Equatable {
    var horizontalPadding: CGFloat
    var verticalPadding: CGFloat
    var sectionSpacing: CGFloat
    var gearRowSpacing: CGFloat
    var sideColumnGap: CGFloat
    var maxBannerPhotoHeight: CGFloat
    var maxSidePhotoHeight: CGFloat
    var sidePhotoWidth: CGFloat
    var showSecondarySpecs: Bool
    var labelFontSize: CGFloat
    var primaryFontSize: CGFloat
    var secondaryFontSize: CGFloat
    var metaFontSize: CGFloat
    var noteFontSize: CGFloat

    static let normal = SOTDShareCardMetrics(
        horizontalPadding: 28,
        verticalPadding: 26,
        sectionSpacing: 15,
        gearRowSpacing: 8,
        sideColumnGap: 18,
        maxBannerPhotoHeight: 268,
        maxSidePhotoHeight: 330,
        sidePhotoWidth: 214,
        showSecondarySpecs: true,
        labelFontSize: 10.5,
        primaryFontSize: 13.5,
        secondaryFontSize: 11,
        metaFontSize: 11.5,
        noteFontSize: 11.5
    )

    static let compactSpacingAndPhoto = SOTDShareCardMetrics(
        horizontalPadding: 20,
        verticalPadding: 18,
        sectionSpacing: 10,
        gearRowSpacing: 5,
        sideColumnGap: 14,
        maxBannerPhotoHeight: 196,
        maxSidePhotoHeight: 242,
        sidePhotoWidth: 184,
        showSecondarySpecs: true,
        labelFontSize: 10,
        primaryFontSize: 13,
        secondaryFontSize: 10.5,
        metaFontSize: 11,
        noteFontSize: 11
    )

    static let omitSecondarySpecs = SOTDShareCardMetrics(
        horizontalPadding: 20,
        verticalPadding: 18,
        sectionSpacing: 9,
        gearRowSpacing: 4.5,
        sideColumnGap: 14,
        maxBannerPhotoHeight: 176,
        maxSidePhotoHeight: 218,
        sidePhotoWidth: 176,
        showSecondarySpecs: false,
        labelFontSize: 10,
        primaryFontSize: 13,
        secondaryFontSize: 10.5,
        metaFontSize: 11,
        noteFontSize: 11
    )
}

struct SOTDShareLayoutPlan: Equatable {
    static let xiaohongshuCanvasSize = CGSize(width: 540, height: 720)

    let canvasSize: CGSize
    let metrics: SOTDShareCardMetrics
    let photoPlacement: SOTDSharePhotoPlacement
    let visibleGearRows: [SOTDShareGearRow]
    let foldedGearCount: Int
    let displayedNote: String?
    let noteWasTruncated: Bool
    let degradationTier: SOTDShareDegradationTier
    let measuredContentHeight: CGFloat
}

enum SOTDShareCardLayoutPlanner {
    static func measureTextHeight(
        _ text: String,
        fontSize: CGFloat,
        weight: NSFont.Weight,
        maxWidth: CGFloat,
        lineSpacing: CGFloat = 2
    ) -> CGFloat {
        guard !text.isEmpty, maxWidth > 1 else { return 0 }
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = lineSpacing
        let attr = NSAttributedString(
            string: text,
            attributes: [.font: font, .paragraphStyle: style]
        )
        let rect = attr.boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return ceil(rect.height) + 2
    }

    static func measureGearRowHeight(
        _ row: SOTDShareGearRow,
        columnWidth: CGFloat,
        metrics: SOTDShareCardMetrics
    ) -> CGFloat {
        let labelH = measureTextHeight(row.slotLabel, fontSize: metrics.labelFontSize, weight: .semibold, maxWidth: columnWidth, lineSpacing: 0)
        let primaryH = measureTextHeight(row.primaryName, fontSize: metrics.primaryFontSize, weight: .semibold, maxWidth: columnWidth, lineSpacing: 1.5)
        var total = labelH + 1.5 + primaryH
        if metrics.showSecondarySpecs, !row.secondarySpecs.isEmpty {
            let specH = measureTextHeight(row.secondarySpecs, fontSize: metrics.secondaryFontSize, weight: .regular, maxWidth: columnWidth, lineSpacing: 1)
            total += 1.5 + specH
        }
        return total + 6 // 底部轻量分隔留白
    }

    static func plan(
        payload: SOTDShareCardPayload,
        photoPixelSize: CGSize?,
        options: SOTDShareCardOptions
    ) -> SOTDShareLayoutPlan {
        let effectivePhotoSize: CGSize? = options.forceTextOnly ? nil : photoPixelSize
        let rawNote: String? = (options.includeFreeNote && !payload.freeNote.isEmpty) ? payload.freeNote : nil

        if options.aspect == .autoFit {
            let canvasWidth: CGFloat = {
                guard let size = effectivePhotoSize, size.width > 0, size.height > 0 else { return 560 }
                let ratio = size.width / size.height
                return ratio > 1.15 ? 600 : 660
            }()
            var metrics = SOTDShareCardMetrics.normal
            if canvasWidth >= 650 {
                metrics.sidePhotoWidth = 256
                metrics.maxSidePhotoHeight = 390
            } else if canvasWidth >= 600 {
                metrics.maxBannerPhotoHeight = 360
            }
            let evaluated = evaluateCandidate(
                canvasWidth: canvasWidth,
                payload: payload,
                photoPixelSize: effectivePhotoSize,
                noteText: rawNote,
                options: options,
                metrics: metrics,
                gearRows: payload.gearRows,
                foldedCount: 0,
                tier: .none,
                noteWasTruncated: false
            )
            let finalHeight = max(360, ceil(evaluated.measuredContentHeight))
            return SOTDShareLayoutPlan(
                canvasSize: CGSize(width: canvasWidth, height: finalHeight),
                metrics: metrics,
                photoPlacement: evaluated.photoPlacement,
                visibleGearRows: payload.gearRows,
                foldedGearCount: 0,
                displayedNote: rawNote,
                noteWasTruncated: false,
                degradationTier: .none,
                measuredContentHeight: evaluated.measuredContentHeight
            )
        }

        // 小红书 3:4 竖版固定画幅 540 × 720 pt：严格按序降级测量
        let fixedSize = SOTDShareLayoutPlan.xiaohongshuCanvasSize
        let maxH = fixedSize.height

        // Tier 0: 正常排版
        let tier0 = evaluateCandidate(
            canvasWidth: fixedSize.width,
            payload: payload,
            photoPixelSize: effectivePhotoSize,
            noteText: rawNote,
            options: options,
            metrics: .normal,
            gearRows: payload.gearRows,
            foldedCount: 0,
            tier: .none,
            noteWasTruncated: false
        )
        if tier0.measuredContentHeight <= maxH {
            return SOTDShareLayoutPlan(
                canvasSize: fixedSize,
                metrics: .normal,
                photoPlacement: tier0.photoPlacement,
                visibleGearRows: payload.gearRows,
                foldedGearCount: 0,
                displayedNote: rawNote,
                noteWasTruncated: false,
                degradationTier: .none,
                measuredContentHeight: tier0.measuredContentHeight
            )
        }

        // Tier 1: 先缩减留白与照片最大高度
        let tier1 = evaluateCandidate(
            canvasWidth: fixedSize.width,
            payload: payload,
            photoPixelSize: effectivePhotoSize,
            noteText: rawNote,
            options: options,
            metrics: .compactSpacingAndPhoto,
            gearRows: payload.gearRows,
            foldedCount: 0,
            tier: .compactSpacingAndPhoto,
            noteWasTruncated: false
        )
        if tier1.measuredContentHeight <= maxH {
            return SOTDShareLayoutPlan(
                canvasSize: fixedSize,
                metrics: .compactSpacingAndPhoto,
                photoPlacement: tier1.photoPlacement,
                visibleGearRows: payload.gearRows,
                foldedGearCount: 0,
                displayedNote: rawNote,
                noteWasTruncated: false,
                degradationTier: .compactSpacingAndPhoto,
                measuredContentHeight: tier1.measuredContentHeight
            )
        }

        // Tier 2: 再省略次要规格
        let tier2 = evaluateCandidate(
            canvasWidth: fixedSize.width,
            payload: payload,
            photoPixelSize: effectivePhotoSize,
            noteText: rawNote,
            options: options,
            metrics: .omitSecondarySpecs,
            gearRows: payload.gearRows,
            foldedCount: 0,
            tier: .omitSecondarySpecs,
            noteWasTruncated: false
        )
        if tier2.measuredContentHeight <= maxH {
            return SOTDShareLayoutPlan(
                canvasSize: fixedSize,
                metrics: .omitSecondarySpecs,
                photoPlacement: tier2.photoPlacement,
                visibleGearRows: payload.gearRows,
                foldedGearCount: 0,
                displayedNote: rawNote,
                noteWasTruncated: false,
                degradationTier: .omitSecondarySpecs,
                measuredContentHeight: tier2.measuredContentHeight
            )
        }

        // Tier 3: 仍放不下 -> 控制备注长度并在底部明确折叠超出装备数量
        let m = SOTDShareCardMetrics.omitSecondarySpecs
        var noteToUse = rawNote
        var truncatedNote = false
        if let n = rawNote, n.count > 90 {
            noteToUse = String(n.prefix(88)) + "…"
            truncatedNote = true
        }

        // 先尝试保留全部装备 + 截断后的备注
        if truncatedNote {
            let withTrimmedNote = evaluateCandidate(
                canvasWidth: fixedSize.width,
                payload: payload,
                photoPixelSize: effectivePhotoSize,
                noteText: noteToUse,
                options: options,
                metrics: m,
                gearRows: payload.gearRows,
                foldedCount: 0,
                tier: .omitSecondarySpecs,
                noteWasTruncated: true
            )
            if withTrimmedNote.measuredContentHeight <= maxH {
                return SOTDShareLayoutPlan(
                    canvasSize: fixedSize,
                    metrics: m,
                    photoPlacement: withTrimmedNote.photoPlacement,
                    visibleGearRows: payload.gearRows,
                    foldedGearCount: 0,
                    displayedNote: noteToUse,
                    noteWasTruncated: true,
                    degradationTier: .omitSecondarySpecs,
                    measuredContentHeight: withTrimmedNote.measuredContentHeight
                )
            }
        }

        // 逐行装入装备，确保总高度严格 <= 720 且底部留出明确的折叠数量提示条
        var bestVisible: [SOTDShareGearRow] = []
        var bestEval = evaluateCandidate(
            canvasWidth: fixedSize.width,
            payload: payload,
            photoPixelSize: effectivePhotoSize,
            noteText: noteToUse,
            options: options,
            metrics: m,
            gearRows: [],
            foldedCount: payload.gearRows.count,
            tier: .foldOverflowGear,
            noteWasTruncated: truncatedNote
        )

        for count in 1...max(1, payload.gearRows.count) {
            let subset = Array(payload.gearRows.prefix(count))
            let folded = payload.gearRows.count - subset.count
            let candidate = evaluateCandidate(
                canvasWidth: fixedSize.width,
                payload: payload,
                photoPixelSize: effectivePhotoSize,
                noteText: noteToUse,
                options: options,
                metrics: m,
                gearRows: subset,
                foldedCount: folded,
                tier: .foldOverflowGear,
                noteWasTruncated: truncatedNote
            )
            if candidate.measuredContentHeight <= maxH {
                bestVisible = subset
                bestEval = candidate
            } else {
                break
            }
        }

        // 若单条极长备注导致 1 件装备都放不下，进一步精简备注以确保至少展示核心装备
        if bestVisible.isEmpty && !payload.gearRows.isEmpty && noteToUse != nil {
            noteToUse = rawNote.map { String($0.prefix(40)) + "…" }
            truncatedNote = true
            for count in 1...payload.gearRows.count {
                let subset = Array(payload.gearRows.prefix(count))
                let folded = payload.gearRows.count - subset.count
                let candidate = evaluateCandidate(
                    canvasWidth: fixedSize.width,
                    payload: payload,
                    photoPixelSize: effectivePhotoSize,
                    noteText: noteToUse,
                    options: options,
                    metrics: m,
                    gearRows: subset,
                    foldedCount: folded,
                    tier: .foldOverflowGear,
                    noteWasTruncated: true
                )
                if candidate.measuredContentHeight <= maxH {
                    bestVisible = subset
                    bestEval = candidate
                } else {
                    break
                }
            }
        }

        let finalFolded = max(0, payload.gearRows.count - bestVisible.count)
        return SOTDShareLayoutPlan(
            canvasSize: fixedSize,
            metrics: m,
            photoPlacement: bestEval.photoPlacement,
            visibleGearRows: bestVisible,
            foldedGearCount: finalFolded,
            displayedNote: noteToUse,
            noteWasTruncated: truncatedNote,
            degradationTier: finalFolded > 0 ? .foldOverflowGear : .omitSecondarySpecs,
            measuredContentHeight: bestEval.measuredContentHeight
        )
    }

    private struct CandidateMeasurement {
        let photoPlacement: SOTDSharePhotoPlacement
        let measuredContentHeight: CGFloat
    }

    private static func evaluateCandidate(
        canvasWidth: CGFloat,
        payload: SOTDShareCardPayload,
        photoPixelSize: CGSize?,
        noteText: String?,
        options: SOTDShareCardOptions,
        metrics: SOTDShareCardMetrics,
        gearRows: [SOTDShareGearRow],
        foldedCount: Int,
        tier: SOTDShareDegradationTier,
        noteWasTruncated: Bool
    ) -> CandidateMeasurement {
        let contentWidth = max(200, canvasWidth - metrics.horizontalPadding * 2)

        // 1. 顶部杂志报头（Kicker + 日期 + 间隔/结果胶囊）
        var headerHeight: CGFloat = 14 + 4 + 28 // Kicker + spacing + Date
        let hasBadgeRow = (options.includeShaveInterval && payload.intervalText != nil)
            || payload.resultText != nil
            || payload.irritationText != nil
        if hasBadgeRow {
            headerHeight += 8 + 24
        }
        headerHeight += 10 // 分隔细线

        // 2. 照片构图：横图通栏，竖图与方图在宽度允许时与装备栏并排，等比完整显示不裁切
        let placement: SOTDSharePhotoPlacement
        if let size = photoPixelSize, size.width > 0, size.height > 0 {
            let ratio = size.width / size.height
            if ratio > 1.15 || contentWidth < 450 {
                // 横图通栏
                let naturalH = contentWidth / ratio
                let fittedH = min(metrics.maxBannerPhotoHeight, naturalH)
                let fittedW = min(contentWidth, fittedH * ratio)
                placement = .topBanner(width: floor(fittedW), height: floor(fittedH))
            } else {
                // 竖图 / 方图并排
                let maxW = min(metrics.sidePhotoWidth, contentWidth * 0.44)
                let naturalH = maxW / ratio
                let fittedH = min(metrics.maxSidePhotoHeight, naturalH)
                let fittedW = min(maxW, fittedH * ratio)
                let gearColW = max(180, contentWidth - fittedW - metrics.sideColumnGap)
                placement = .sideBySide(photoWidth: floor(fittedW), photoHeight: floor(fittedH), gearColumnWidth: floor(gearColW))
            }
        } else {
            placement = .none
        }

        // 3. 测量主内容区（照片 + 装备列表）
        let gearColumnWidth: CGFloat
        switch placement {
        case .sideBySide(_, _, let colW): gearColumnWidth = colW
        case .topBanner, .none: gearColumnWidth = contentWidth
        }

        var gearListHeight: CGFloat = 16 // "SETUP / 本日装备" 小标题
        if gearRows.isEmpty {
            gearListHeight += 20
        } else {
            for (idx, row) in gearRows.enumerated() {
                gearListHeight += measureGearRowHeight(row, columnWidth: gearColumnWidth, metrics: metrics)
                if idx + 1 < gearRows.count {
                    gearListHeight += metrics.gearRowSpacing
                }
            }
        }
        if foldedCount > 0 {
            gearListHeight += 8 + 26 // 折叠数量明示胶囊
        }

        let mainBodyHeight: CGFloat
        switch placement {
        case .none:
            mainBodyHeight = gearListHeight
        case .topBanner(_, let photoH):
            mainBodyHeight = photoH + metrics.sectionSpacing + gearListHeight
        case .sideBySide(_, let photoH, _):
            mainBodyHeight = max(photoH, gearListHeight)
        }

        // 4. 流程与过程摘要
        var metaHeight: CGFloat = 0
        let metaLine = [payload.passesSummary, payload.prepSummary].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        if !metaLine.isEmpty {
            metaHeight = metrics.sectionSpacing + 10 + measureTextHeight(metaLine, fontSize: metrics.metaFontSize, weight: .medium, maxWidth: contentWidth, lineSpacing: 2)
        }

        // 5. 可选个人自由备注
        var noteHeight: CGFloat = 0
        if let noteText, !noteText.isEmpty {
            let textH = measureTextHeight(noteText, fontSize: metrics.noteFontSize, weight: .regular, maxWidth: contentWidth - 22, lineSpacing: 2.5)
            noteHeight = metrics.sectionSpacing + textH + 18
        }

        // 6. 杂志底栏页脚
        let footerHeight: CGFloat = metrics.sectionSpacing + 18

        let totalHeight = metrics.verticalPadding * 2
            + headerHeight
            + metrics.sectionSpacing
            + mainBodyHeight
            + metaHeight
            + noteHeight
            + footerHeight

        return CandidateMeasurement(photoPlacement: placement, measuredContentHeight: totalHeight)
    }
}

// MARK: - 杂志风 SOTD 分享卡 SwiftUI 视图与 2× ImageRenderer 统一导出器

struct SOTDShareRenderedCard {
    let plan: SOTDShareLayoutPlan
    let cgImage: CGImage
    let nsImage: NSImage
    let pngData: Data
    let pixelWidth: Int
    let pixelHeight: Int
}

struct SOTDShareCardView: View {
    let payload: SOTDShareCardPayload
    let photoImage: CGImage?
    let options: SOTDShareCardOptions
    let plan: SOTDShareLayoutPlan

    private var isDark: Bool { options.theme == .darkFilm }

    private var paperBackground: Color {
        isDark
            ? Color(red: 0.085, green: 0.088, blue: 0.098)
            : Color(red: 0.980, green: 0.974, blue: 0.960)
    }

    private var frameBackground: Color {
        isDark
            ? Color(red: 0.135, green: 0.140, blue: 0.154)
            : Color.white
    }

    private var primaryInk: Color {
        isDark ? Color(red: 0.945, green: 0.942, blue: 0.925) : Color(red: 0.115, green: 0.120, blue: 0.135)
    }

    private var secondaryInk: Color {
        isDark ? Color.white.opacity(0.66) : Color.black.opacity(0.56)
    }

    private var tertiaryInk: Color {
        isDark ? Color.white.opacity(0.42) : Color.black.opacity(0.38)
    }

    private var hairlineColor: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }

    private var subtleFill: Color {
        isDark ? Color.white.opacity(0.065) : Color.black.opacity(0.042)
    }

    private var formattedEditorialDate: String {
        payload.date.replacingOccurrences(of: "-", with: ".")
    }

    private var metaLine: String {
        [payload.passesSummary, payload.prepSummary].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    var body: some View {
        let m = plan.metrics
        VStack(alignment: .leading, spacing: 0) {
            // 1. 杂志报头
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("SHAVE OF THE DAY")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(2.0)
                        .foregroundStyle(ShaveTheme.accent)
                    Spacer()
                    Text("WETSHAVE JOURNAL")
                        .font(.system(size: 9.5, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(tertiaryInk)
                }

                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(formattedEditorialDate)
                        .font(.system(size: 24, weight: .bold, design: .serif))
                        .foregroundStyle(primaryInk)

                    Spacer()

                    if options.includeShaveInterval, let interval = payload.intervalText {
                        Text(interval)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(secondaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(subtleFill))
                    }
                }

                if payload.resultText != nil || payload.irritationText != nil {
                    HStack(spacing: 6) {
                        if let res = payload.resultText {
                            Text(res)
                                .font(.system(size: 11, weight: .semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(payload.resultIsBBS ? ShaveTheme.forest : ShaveTheme.forest.opacity(0.16)))
                                .foregroundStyle(payload.resultIsBBS ? Color.white : ShaveTheme.forest)
                        }
                        if let irr = payload.irritationText {
                            let c = ShaveTheme.irritationColor(payload.irritationLevel)
                            Text(irr)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(c.opacity(0.16)))
                                .foregroundStyle(c)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            Rectangle()
                .fill(hairlineColor)
                .frame(height: 1)
                .padding(.top, 10)

            // 2. 主体构图区（通栏横图 / 并排竖方图 / 纯文字排版）
            Group {
                switch plan.photoPlacement {
                case .none:
                    gearColumnView(width: plan.canvasSize.width - m.horizontalPadding * 2)

                case .topBanner(let w, let h):
                    VStack(alignment: .leading, spacing: m.sectionSpacing) {
                        if let photoImage {
                            photoFrame(image: photoImage, width: w, height: h)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                        gearColumnView(width: plan.canvasSize.width - m.horizontalPadding * 2)
                    }

                case .sideBySide(let pw, let ph, let gearW):
                    HStack(alignment: .top, spacing: m.sideColumnGap) {
                        if let photoImage {
                            photoFrame(image: photoImage, width: pw, height: ph)
                        }
                        gearColumnView(width: gearW)
                    }
                }
            }
            .padding(.top, m.sectionSpacing)

            // 3. 剃须过程与流程摘要
            if !metaLine.isEmpty {
                Rectangle()
                    .fill(hairlineColor)
                    .frame(height: 0.75)
                    .padding(.top, m.sectionSpacing)

                Text(metaLine)
                    .font(.system(size: m.metaFontSize, weight: .medium))
                    .foregroundStyle(secondaryInk)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }

            // 4. 可选个人自由备注（默认隐藏）
            if let note = plan.displayedNote, !note.isEmpty {
                HStack(alignment: .top, spacing: 9) {
                    Capsule()
                        .fill(ShaveTheme.accent.opacity(0.65))
                        .frame(width: 2.5)
                    Text(note)
                        .font(.system(size: m.noteFontSize))
                        .foregroundStyle(primaryInk.opacity(0.86))
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(subtleFill))
                .padding(.top, m.sectionSpacing)
            }

            Spacer(minLength: 0)

            // 5. 杂志页脚
            HStack {
                Text(L10n.t("湿剃日记 · 慢享每日剃须仪式", "WetShave Journal · Daily Shave Ritual"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(tertiaryInk)
                Spacer()
                Text(payload.date)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(tertiaryInk)
            }
            .padding(.top, m.sectionSpacing)
        }
        .padding(.horizontal, m.horizontalPadding)
        .padding(.vertical, m.verticalPadding)
        .frame(width: plan.canvasSize.width, height: plan.canvasSize.height, alignment: .topLeading)
        .background(paperBackground)
        .overlay(
            Rectangle()
                .stroke(hairlineColor, lineWidth: 1)
        )
    }

    private func photoFrame(image: CGImage, width: CGFloat, height: CGFloat) -> some View {
        Image(decorative: image, scale: 1.0)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: width, height: height)
            .background(frameBackground)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(hairlineColor, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.08), radius: 8, y: 3)
    }

    private func gearColumnView(width: CGFloat) -> some View {
        let m = plan.metrics
        return VStack(alignment: .leading, spacing: m.gearRowSpacing) {
            Text(L10n.t("本日装备 · SETUP", "SETUP"))
                .font(.system(size: 10, weight: .bold))
                .tracking(1.3)
                .foregroundStyle(tertiaryInk)
                .padding(.bottom, 2)

            if plan.visibleGearRows.isEmpty {
                Text(L10n.t("未记录装备", "No gear recorded"))
                    .font(.system(size: m.primaryFontSize))
                    .foregroundStyle(secondaryInk)
            } else {
                ForEach(Array(plan.visibleGearRows.enumerated()), id: \.element.id) { idx, row in
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(row.slotLabel)
                            .font(.system(size: m.labelFontSize, weight: .semibold))
                            .foregroundStyle(tertiaryInk)
                        Text(row.primaryName)
                            .font(.system(size: m.primaryFontSize, weight: .semibold))
                            .foregroundStyle(primaryInk)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                        if m.showSecondarySpecs, !row.secondarySpecs.isEmpty {
                            Text(row.secondarySpecs)
                                .font(.system(size: m.secondaryFontSize))
                                .foregroundStyle(secondaryInk)
                                .lineSpacing(1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .padding(.bottom, idx + 1 < plan.visibleGearRows.count ? 5 : 0)
                    .overlay(alignment: .bottom) {
                        if idx + 1 < plan.visibleGearRows.count {
                            Rectangle()
                                .fill(hairlineColor.opacity(0.75))
                                .frame(height: 0.6)
                        }
                    }
                }
            }

            if plan.foldedGearCount > 0 {
                HStack(spacing: 5) {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.system(size: 11))
                    Text(L10n.t("另有 \(plan.foldedGearCount) 项装备已折叠", "+\(plan.foldedGearCount) more gear item(s) folded"))
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(ShaveTheme.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(ShaveTheme.accentSoft))
                .padding(.top, 4)
            }
        }
        .frame(width: width, alignment: .leading)
    }
}

@MainActor
enum SOTDShareCardRenderer {
    static func render(
        payload: SOTDShareCardPayload,
        photoImage: CGImage?,
        options: SOTDShareCardOptions
    ) -> SOTDShareRenderedCard? {
        let effectivePhoto: CGImage? = options.forceTextOnly ? nil : photoImage
        let pixelSize: CGSize? = effectivePhoto.map { CGSize(width: $0.width, height: $0.height) }
        let plan = SOTDShareCardLayoutPlanner.plan(payload: payload, photoPixelSize: pixelSize, options: options)

        let cardView = SOTDShareCardView(
            payload: payload,
            photoImage: effectivePhoto,
            options: options,
            plan: plan
        )

        let renderer = ImageRenderer(content: cardView)
        renderer.scale = 2.0
        renderer.proposedSize = ProposedViewSize(plan.canvasSize)

        guard let cgImage = renderer.cgImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: plan.canvasSize.width, height: plan.canvasSize.height)
        guard let pngData = rep.representation(using: .png, properties: [:]), !pngData.isEmpty else {
            return nil
        }
        let nsImage = NSImage(size: NSSize(width: plan.canvasSize.width, height: plan.canvasSize.height))
        nsImage.addRepresentation(rep)

        return SOTDShareRenderedCard(
            plan: plan,
            cgImage: cgImage,
            nsImage: nsImage,
            pngData: pngData,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height
        )
    }
}
