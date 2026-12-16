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
    case darkFilm, barber, instant, minimal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lightPaper: return L10n.t("浅色纸感", "Light Paper")
        case .barber: return L10n.t("英伦理容", "Barbershop")
        case .instant: return L10n.t("拍立得", "Instant")
        case .minimal: return L10n.t("极简", "Minimal")
        case .darkFilm: return L10n.t("暗色胶片", "Dark Film")
        }
    }
}

enum SOTDShareLanguage: String, CaseIterable, Identifiable {
    case chinese, english

    var id: Self { self }
    var label: String { self == .chinese ? "中文" : "English" }

    func gearLabel(_ category: GearCategory) -> String {
        guard self == .english else { return category.rawValue }
        switch category {
        case .razor: return "Razor"
        case .blade: return "Blade"
        case .brush: return "Brush"
        case .soap: return "Soap"
        case .preShave: return "Pre-Shave"
        case .afterShave: return "Aftershave"
        case .bowl: return "Bowl"
        }
    }

    func passLabel(_ pass: ShavePassType) -> String {
        guard self == .english else { return pass.rawValue }
        switch pass {
        case .wtg: return "WTG"
        case .xtg: return "XTG"
        case .atg: return "ATG"
        case .pickup: return "Touch-up"
        }
    }

    func irritationLabel(_ irritation: IrritationLevel) -> String {
        guard self == .english else { return irritation.rawValue }
        switch irritation {
        case .painless: return "Painless"
        case .mild: return "Mild"
        case .stinging: return "Stinging"
        }
    }
}

struct SOTDShareCardOptions: Hashable {
    var theme: SOTDShareTheme = .lightPaper
    var language: SOTDShareLanguage = .chinese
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
    var brand: String = ""

    var caption: String {
        brand.isEmpty ? slotLabel : "\(slotLabel) · \(brand)"
    }
}

struct SOTDShareCardPayload: Equatable {
    let entryID: String
    let date: String
    let intervalText: String?
    let resultText: String?
    let resultIsBBS: Bool
    let irritationText: String?
    let gearRows: [SOTDShareGearRow]
    let prepSummary: String
    let passesSummary: String
    let freeNote: String

    var metaLine: String {
        [passesSummary, prepSummary].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    @MainActor
    static func make(from entry: JournalEntry, store: JournalStore, language: SOTDShareLanguage = .chinese) -> SOTDShareCardPayload {
        let isEn = language == .english
        let proc = store.parsedProcess(for: entry)
        let interval = store.statisticsSnapshot.intervalByEntryID[entry.id]?.label(isEnglish: isEn)

        func makeRow(category: GearCategory, raw: String, idx: Int, total: Int) -> SOTDShareGearRow {
            let (_, ov) = store.resolveGear(category: category, rawValue: raw)
            let rawBrand = ov.brand.trimmingCharacters(in: .whitespacesAndNewlines)
            let brand = BrandLogoCache.shouldSkipBrand(rawBrand) ? "" : rawBrand
            let catalog = store.catalogSnapshot
            let item = catalog.item(for: GearIdentity(category: category, override: ov))
            var model = item.map { catalog.modelLabel(for: $0) } ?? ov.displayModel
            if !brand.isEmpty, let prefix = model.range(of: brand, options: [.anchored, .caseInsensitive]),
               let next = model[prefix.upperBound...].first, next.isWhitespace {
                model = model[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var extras: [String] = []
            switch category {
            case .razor:
                if let gap = GearSpecFormatter.shortSpecTag(ov.gapOrSpec) { extras.append(gap) }
                if let material = ov.material?.trimmingCharacters(in: .whitespacesAndNewlines), !material.isEmpty {
                    extras.append(L10n.materialDisplay(material, isEnglish: isEn))
                }
            case .blade:
                let parsed = GearKnowledgeBase.parseBladeUsage(raw)
                if let u = parsed.useCount {
                    extras.append(isEn ? L10n.ordinal(u) : "第 \(u) 次")
                }
            default:
                break
            }

            let baseLabel = language.gearLabel(category)
            let slotLabel = total > 1 ? "\(baseLabel) \(idx + 1)" : baseLabel
            return SOTDShareGearRow(
                id: "\(category.rawValue)-\(idx)",
                category: category,
                slotLabel: slotLabel,
                primaryName: model.isEmpty ? raw : model,
                secondarySpecs: extras.filter { !model.components(separatedBy: " · ").contains($0) }.joined(separator: " · "),
                brand: brand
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
        if !entry.loadingMethod.isEmpty { prepParts.append(L10n.loadingDisplay(entry.loadingMethod, isEnglish: isEn)) }
        if !entry.pureLatheringMethod.isEmpty { prepParts.append(L10n.latheringDisplay(entry.pureLatheringMethod, isEnglish: isEn)) }
        if entry.hotTowel { prepParts.append(isEn ? "Hot Towel" : "热敷") }
        if entry.afterShower.hasPrefix("是") { prepParts.append(isEn ? "Post-shower" : "浴后") }
        if entry.alum.hasPrefix("是") { prepParts.append(isEn ? "Alum" : "明矾") }

        let passesStr = proc.passes.map { step in
            if step.setting.isEmpty { return language.passLabel(step.pass) }
            return isEn ? "\(language.passLabel(step.pass)) (#\(step.setting))" : "\(language.passLabel(step.pass))(\(step.setting)档)"
        }.joined(separator: isEn ? " · " : " / ")

        return SOTDShareCardPayload(
            entryID: entry.id,
            date: entry.date,
            intervalText: interval,
            resultText: proc.result?.rawValue,
            resultIsBBS: proc.result == .bbs,
            irritationText: proc.irritation.map(language.irritationLabel),
            gearRows: rows,
            prepSummary: prepParts.joined(separator: " · "),
            passesSummary: passesStr,
            freeNote: proc.note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

// MARK: - 自适应画廊布局

enum SOTDSharePhotoPlacement: Equatable {
    case none
    case topBanner(width: CGFloat, height: CGFloat)
}

struct SOTDShareLayoutPlan: Equatable {
    let canvasSize: CGSize
    let photoPlacement: SOTDSharePhotoPlacement
    let visibleGearRows: [SOTDShareGearRow]
    let displayedNote: String?
}

enum SOTDShareGalleryLayout {
    static let horizontalInset: CGFloat = 24
    static let topInset: CGFloat = 15
    static let bottomInset: CGFloat = 15
    static let headerHeight: CGFloat = 34
    static let sectionGap: CGFloat = 8
    static let columnGap: CGFloat = 24
    static let rowGap: CGFloat = 8
    static let logoWidth: CGFloat = 50
    static let logoHeight: CGFloat = 40
    static let logoGap: CGFloat = 10
    static let gearTextGap: CGFloat = 1
    static let captionSize: CGFloat = 11
    static let nameSize: CGFloat = 18
    static let specSize: CGFloat = 11.5
    static let footerSize: CGFloat = 11.5
    static let wordmarkWidth: CGFloat = 140
    static let footerGap: CGFloat = 12
    static let noteInset: CGFloat = 8
    static let emptyGearHeight: CGFloat = 24

    static func columnWidth(for canvasWidth: CGFloat) -> CGFloat {
        (canvasWidth - horizontalInset * 2 - columnGap) / 2
    }
}

enum SOTDShareCardLayoutPlanner {
    private typealias Layout = SOTDShareGalleryLayout

    static func plan(
        payload: SOTDShareCardPayload,
        photoPixelSize: CGSize?,
        options: SOTDShareCardOptions
    ) -> SOTDShareLayoutPlan {
        let photoSize = options.forceTextOnly ? nil : photoPixelSize
        let ratio = photoSize.flatMap { size in
            size.width > 0 && size.height > 0 ? size.height / size.width : nil
        }
        let width: CGFloat = ratio == nil ? 560 : 600
        let margins = 2 * options.theme.photoInset
        let photoHeight = ratio.map { ceil((width - margins) * min(1.4, max(0.45, $0))) + margins } ?? 0
        let placement: SOTDSharePhotoPlacement = photoHeight > 0 ? .topBanner(width: width, height: photoHeight) : .none
        let note = options.includeFreeNote && !payload.freeNote.isEmpty ? payload.freeNote : nil
        let contentHeight = options.theme.mastheadHeight + photoHeight + measureContent(
            canvasWidth: width, metaLine: payload.metaLine, rows: payload.gearRows, note: note
        )
        return SOTDShareLayoutPlan(
            canvasSize: CGSize(width: width, height: max(280, ceil(contentHeight))),
            photoPlacement: placement, visibleGearRows: payload.gearRows, displayedNote: note
        )
    }

    private static func measureContent(
        canvasWidth: CGFloat,
        metaLine: String,
        rows: [SOTDShareGearRow],
        note: String?
    ) -> CGFloat {
        let columnWidth = Layout.columnWidth(for: canvasWidth)
        let textWidth = columnWidth - Layout.logoWidth - Layout.logoGap

        let gridHeight = stride(from: 0, to: rows.count, by: 2).reduce(CGFloat.zero) { height, start in
            let band = rows[start..<min(start + 2, rows.count)]
            let tallest = band.map { row in
                let nameHeight = measureText(row.primaryName, size: Layout.nameSize, weight: .semibold,
                                             width: textWidth)
                let caption = lineHeight(size: Layout.captionSize, weight: .semibold)
                let specs = row.secondarySpecs.isEmpty ? 0 : Layout.gearTextGap + measureText(
                    row.secondarySpecs, size: Layout.specSize, weight: .regular,
                    width: textWidth
                )
                return max(Layout.logoHeight, caption + Layout.gearTextGap + nameHeight + specs)
            }.max() ?? 0
            return height + tallest + (start > 0 ? Layout.rowGap : 0)
        }

        let contentWidth = canvasWidth - Layout.horizontalInset * 2
        let metaHeight = measureText(metaLine, size: Layout.footerSize, weight: .medium,
                                     width: contentWidth - Layout.wordmarkWidth - Layout.footerGap)
        let footerHeight = max(metaHeight, lineHeight(size: 10, weight: .semibold))
        let noteHeight = note.map {
            Layout.sectionGap + Layout.noteInset * 2
                + measureText($0, size: Layout.footerSize, weight: .regular, width: contentWidth - Layout.noteInset * 2)
        } ?? 0

        return Layout.topInset + Layout.headerHeight + Layout.sectionGap + 1 + Layout.sectionGap
            + (rows.isEmpty ? Layout.emptyGearHeight : gridHeight) + noteHeight
            + Layout.sectionGap + 1 + Layout.sectionGap + footerHeight + Layout.bottomInset
    }

    private static func lineHeight(size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return ceil(font.ascender - font.descender + font.leading) + 1
    }

    private static func measureText(
        _ text: String, size: CGFloat, weight: NSFont.Weight, width: CGFloat
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return max(lineHeight(size: size, weight: weight), ceil(rect.height) + 2)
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
    private typealias Layout = SOTDShareGalleryLayout

    let payload: SOTDShareCardPayload
    let photoImage: CGImage?
    let options: SOTDShareCardOptions
    let plan: SOTDShareLayoutPlan

    private var isDark: Bool { options.theme == .darkFilm }

    private var paperBackground: Color { options.theme.paper }
    private var primaryInk: Color { options.theme.ink }

    private var secondaryInk: Color {
        isDark ? Color.white.opacity(0.66) : Color.black.opacity(0.60)
    }

    private var hairlineColor: Color {
        isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.12)
    }

    private var subtleFill: Color {
        isDark ? Color.white.opacity(0.065) : Color.black.opacity(0.045)
    }

    var body: some View {
        VStack(spacing: 0) {
            SOTDMasthead(theme: options.theme)
            if let photoImage, case .topBanner(let width, let height) = plan.photoPlacement {
                let inset = options.theme.photoInset
                photoBanner(image: photoImage, width: width - 2 * inset, height: height - 2 * inset)
                    .clipShape(RoundedRectangle(cornerRadius: options.theme == .minimal ? 14 : 0))
                    .saturation(options.theme == .instant ? 0.85 : 1)
                    .overlay {
                        if options.theme == .instant {
                            Rectangle().strokeBorder(.black.opacity(0.18), lineWidth: 1)
                        }
                    }
                    .padding(inset)
            }

            VStack(alignment: .leading, spacing: 0) {
                dateAndResult
                rule.padding(.vertical, Layout.sectionGap)
                gearGrid

                if let note = plan.displayedNote, !note.isEmpty {
                    Text(note)
                        .font(.system(size: Layout.footerSize))
                        .foregroundStyle(secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Layout.noteInset)
                        .background(subtleFill, in: RoundedRectangle(cornerRadius: 5))
                        .padding(.top, Layout.sectionGap)
                }

                Spacer(minLength: 0)
                rule.padding(.vertical, Layout.sectionGap)
                footer
            }
            .padding(.horizontal, Layout.horizontalInset)
            .padding(.top, Layout.topInset)
            .padding(.bottom, Layout.bottomInset)
        }
        .frame(width: plan.canvasSize.width, height: plan.canvasSize.height, alignment: .top)
        .background(paperBackground)
    }

    private var dateAndResult: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(payload.date.replacingOccurrences(of: "-", with: "."))
                .font(.system(size: 26, weight: options.theme == .minimal ? .bold : .semibold, design: options.theme.dateDesign))
                .monospacedDigit()
                .foregroundStyle(primaryInk)
                .lineLimit(1)
                .layoutPriority(1)

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                if let result = payload.resultText {
                    Text(result)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(payload.resultIsBBS ? ShaveTheme.forest : subtleFill, in: Capsule())
                        .foregroundStyle(payload.resultIsBBS ? Color.white : primaryInk)
                }
                let details = [payload.irritationText, options.includeShaveInterval ? payload.intervalText : nil]
                    .compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .foregroundStyle(secondaryInk)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
        }
        .frame(height: Layout.headerHeight)
    }

    private var rule: some View {
        Rectangle().fill(options.theme == .barber ? primaryInk : hairlineColor).frame(height: 1).opacity(options.theme == .minimal ? 0 : 1)
    }

    private func photoBanner(image: CGImage, width: CGFloat, height: CGFloat) -> some View {
        let photo = Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
        let photoAspect = CGFloat(image.width) / CGFloat(image.height)
        let bannerAspect = width / height
        return ZStack {
            if abs(photoAspect / bannerAspect - 1) > 0.01 {
                photo
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .blur(radius: 24)
                    .overlay(Color.black.opacity(0.28))
            }
            photo
                .scaledToFit()
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .clipped()
    }

    private var gearGrid: some View {
        let rows = plan.visibleGearRows
        let columnWidth = Layout.columnWidth(for: plan.canvasSize.width)
        return VStack(alignment: .leading, spacing: 0) {
            if rows.isEmpty {
                Text(options.language == .english ? "No gear recorded" : "未记录装备")
                    .font(.system(size: Layout.nameSize))
                    .foregroundStyle(secondaryInk)
                    .frame(height: Layout.emptyGearHeight)
            }

            VStack(alignment: .leading, spacing: Layout.rowGap) {
                ForEach(Array(stride(from: 0, to: rows.count, by: 2)), id: \.self) { start in
                    HStack(alignment: .top, spacing: Layout.columnGap) {
                        ForEach(rows[start..<min(start + 2, rows.count)]) { row in
                            gearCell(row, width: columnWidth)
                        }
                    }
                }
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gearCell(_ row: SOTDShareGearRow, width: CGFloat) -> some View {
        HStack(alignment: .center, spacing: Layout.logoGap) {
            if options.theme != .minimal { logo(row) }

            VStack(alignment: .leading, spacing: Layout.gearTextGap) {
                Text(row.caption)
                    .font(.system(size: Layout.captionSize, weight: .semibold))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                Text(row.primaryName)
                    .font(.system(size: Layout.nameSize, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if !row.secondarySpecs.isEmpty {
                    Text(row.secondarySpecs)
                        .font(.system(size: Layout.specSize))
                        .foregroundStyle(secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
    }

    private func logo(_ row: SOTDShareGearRow) -> some View {
        Group {
            if row.brand.isEmpty {
                Image(systemName: row.category.icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(secondaryInk)
            } else {
                BrandAvatarView(brand: row.brand, size: 32, maxWidth: Layout.logoWidth - 6, requestsMissingLogo: false)
            }
        }
        .frame(width: Layout.logoWidth, height: Layout.logoHeight)
        .background(subtleFill, in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: Layout.footerGap) {
            Text(payload.metaLine)
                .font(.system(size: Layout.footerSize, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(options.theme == .instant ? "WETSHAVE   /   SOTD" : "WETSHAVE JOURNAL")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.35)
                .fixedSize()
                .frame(width: Layout.wordmarkWidth, alignment: .trailing)
        }
        .foregroundStyle(secondaryInk)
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

        let renderer = ImageRenderer(
            content: cardView.environment(\.colorScheme, options.theme == .darkFilm ? .dark : .light)
        )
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
