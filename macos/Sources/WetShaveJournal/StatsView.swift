import SwiftUI
import Charts
import AppKit

struct StatsView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let onSeedSetup: (SetupSeedRequest) -> Void

    // 第一行：大盘折线图状态
    @State private var trendRange: TrendRange = .months12
    @State private var trendMetric: TrendMetric = .frequency
    @State private var hoveredTrendMonth: String? = nil

    // 第二行：两张环状图 + 一张柱状图各自独立下拉维度
    @State private var leftDonutDimension: DonutDimension = .razorType
    @State private var middleDonutDimension: DonutDimension = .brushMaterial
    @State private var rightBarDimension: BarDimension = .irritation

    // 第三行：双 TOP 10 榜状态
    @State private var brandRankingScope: BrandRankingScope = .category(.razor)
    @State private var brandRankingMetric: BrandRankingMetric = .uses
    @State private var rightRankingMode: RightRankingMode = .mostUsed(.razor)

    // 第四行：搭配与刀片寿命状态
    @State private var comboFilter: ComboRankMode = .best
    @State private var selectedComboRazorIdentity: GearIdentity? = nil
    @State private var comboRazorSortMode: ComboRazorSortMode = .uses
    @State private var expandAllCombos: Bool = false
    @State private var bladeSortMode: BladeSortMode = .avgLongevity
    @State private var expandAllBlades: Bool = false

    // 响应式可用内容宽度
    @State private var contentWidth: CGFloat = 1000

    // AI 功能 ④：个人湿剃复盘诊断
    @State private var isGeneratingDiagnosis: Bool = false
    @State private var diagnosisText: String = ""
    @State private var diagnosisModel: String = ""
    @State private var diagnosisNotice: String? = nil

    enum TrendRange: String, CaseIterable, Identifiable {
        case months3, months6, months9, months12, all
        var id: String { rawValue }
        var monthsLimit: Int? {
            switch self {
            case .months3: return 3
            case .months6: return 6
            case .months9: return 9
            case .months12: return 12
            case .all: return nil
            }
        }
        var label: String {
            switch self {
            case .months3: return L10n.t("近 3 月", "3M")
            case .months6: return L10n.t("近 6 月", "6M")
            case .months9: return L10n.t("近 9 月", "9M")
            case .months12: return L10n.t("近 1 年", "1Y")
            case .all: return L10n.t("全部", "All")
            }
        }
    }

    enum TrendMetric: String, CaseIterable, Identifiable {
        case frequency, painlessRate, bbsRate
        var id: String { rawValue }
        var label: String {
            switch self {
            case .frequency: return L10n.t("刮剃频次", "Shave Count")
            case .painlessRate: return L10n.t("无痛率走势", "Painless Rate")
            case .bbsRate: return L10n.t("BBS 率走势", "BBS Rate")
            }
        }
    }

    enum DonutDimension: String, CaseIterable, Identifiable {
        case razorType, razorMaterial, plateType, bladeType, brushMaterial, brushKnotSize
        case shaveResult, lathering, loading, passStructure
        var id: String { rawValue }
        var label: String {
            switch self {
            case .razorType: return L10n.t("剃须刀类型", "Razor Types")
            case .razorMaterial: return L10n.t("剃须刀材质", "Razor Materials")
            case .plateType: return L10n.t("底板类型", "Plate Types")
            case .bladeType: return L10n.t("刀片类型", "Blade Types")
            case .brushMaterial: return L10n.t("剃须刷毛材", "Brush Hair")
            case .brushKnotSize: return L10n.t("剃须刷结径", "Knot Sizes")
            case .shaveResult: return L10n.t("净度结果", "Shave Results")
            case .lathering: return L10n.t("起泡方式", "Lather Method")
            case .loading: return L10n.t("取皂方式", "Loading Method")
            case .passStructure: return L10n.t("刮剃道数", "Pass Structure")
            }
        }
    }

    enum BarDimension: String, CaseIterable, Identifiable {
        case irritation, result, weekday, interval, habitComfort
        var id: String { rawValue }
        var label: String {
            switch self {
            case .irritation: return L10n.t("肤感分布", "Comfort")
            case .result: return L10n.t("净度分布", "Results")
            case .weekday: return L10n.t("星期习惯", "By Weekday")
            case .interval: return L10n.t("刮剃间隔", "Shave Interval")
            case .habitComfort: return L10n.t("不同习惯下的无痛率", "Painless Rate by Habit")
            }
        }
    }

    enum BrandRankingScope: Hashable {
        case allCombined
        case category(GearCategory)
        var label: String {
            switch self {
            case .allCombined: return L10n.t("全器材综合", "All Gear")
            case .category(let cat): return cat.displayName
            }
        }
    }

    enum BrandRankingMetric: String, CaseIterable, Identifiable {
        case uses, ownedCount
        var id: String { rawValue }
        var label: String {
            switch self {
            case .uses: return L10n.t("使用次数", "Uses")
            case .ownedCount: return L10n.t("持有件数", "Owned")
            }
        }
    }

    enum RightRankingMode: Hashable {
        case mostUsed(GearCategory)
        case dustGathering
        case highestPainlessRazor
        case highestBBSRazor
        case razorMaterials
        case brushKnotSizes
        case brushHandleBrands

        var label: String {
            switch self {
            case .mostUsed(let cat): return L10n.t("最常用\(cat.displayName)", "Top \(cat.displayName)")
            case .dustGathering: return L10n.t("吃灰最久（在用）", "Most Neglected (Active)")
            case .highestPainlessRazor: return L10n.t("高无痛率剃须刀 (n≥3)", "Highest Painless Razors (n≥3)")
            case .highestBBSRazor: return L10n.t("高 BBS 率剃须刀 (n≥3)", "Highest BBS Razors (n≥3)")
            case .razorMaterials: return L10n.t("剃须刀材质", "Razor Materials")
            case .brushKnotSizes: return L10n.t("剃须刷结径", "Brush Knot Sizes")
            case .brushHandleBrands: return L10n.t("剃须刷柄品牌", "Brush Handle Brands")
            }
        }
    }

    enum ComboRankMode: String, CaseIterable, Identifiable {
        case best = "黄金搭配"
        case warning = "避雷/易刺激"
        case mostUsed = "最常用组合"
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .best: return L10n.t("黄金搭配", "Top Combos")
            case .warning: return L10n.t("易刺激", "Irritation")
            case .mostUsed: return L10n.t("最常用", "Most Used")
            }
        }
    }

    enum BladeSortMode: String, CaseIterable, Identifiable {
        case avgLongevity, totalShaves, maxSingle
        var id: String { rawValue }
        var label: String {
            switch self {
            case .avgLongevity: return L10n.t("按平均寿命", "Avg Cycle")
            case .totalShaves: return L10n.t("按累计次数", "Total Uses")
            case .maxSingle: return L10n.t("按单片最高", "Max Single")
            }
        }
    }

    struct SliceDatum: Identifiable {
        let id: String
        let label: String
        let count: Int
        var valueLabel: String? = nil
        var subtitle: String? = nil
    }

    struct TrendPlotPoint: Identifiable {
        let id: String
        let month: String
        let monthLabel: String
        let raw: MonthlyShavePoint
        let numericValue: Double?
        let segmentID: Int
    }

    private var entries: [JournalEntry] { store.database.entries }
    private var snapshot: StatisticsSnapshot { store.statisticsSnapshot }

    // MARK: - 第一行大盘折线数据（区间比率 = 区间总分子 / 区间总分母；空样本月份断开折线并显示 —）

    private var filteredTrendPoints: [MonthlyShavePoint] {
        let all = snapshot.monthlyTrend
        guard let limit = trendRange.monthsLimit, all.count > limit else { return all }
        return Array(all.suffix(limit))
    }

    private var trendPlotPoints: [TrendPlotPoint] {
        var result: [TrendPlotPoint] = []
        var segment = 0
        var inSegment = false
        for pt in filteredTrendPoints {
            let parts = pt.month.split(separator: "-")
            let label = parts.count == 2 ? "\(parts[0].suffix(2))/\(parts[1])" : pt.month
            let val: Double?
            switch trendMetric {
            case .frequency:
                val = Double(pt.count)
            case .painlessRate:
                val = pt.painlessRate.map { $0 * 100.0 }
            case .bbsRate:
                val = pt.bbsRate.map { $0 * 100.0 }
            }
            if val != nil {
                if !inSegment {
                    segment += 1
                    inSegment = true
                }
            } else {
                inSegment = false
            }
            result.append(TrendPlotPoint(id: pt.month, month: pt.month, monthLabel: label, raw: pt, numericValue: val, segmentID: segment))
        }
        return result
    }

    private var trendAverageValue: Double? {
        let pts = filteredTrendPoints
        guard !pts.isEmpty else { return nil }
        switch trendMetric {
        case .frequency:
            let total = pts.reduce(0) { $0 + $1.count }
            return Double(total) / Double(pts.count)
        case .painlessRate:
            let num = pts.reduce(0) { $0 + $1.painlessCount }
            let den = pts.reduce(0) { $0 + $1.validIrritationCount }
            return den > 0 ? (Double(num) / Double(den)) * 100.0 : nil
        case .bbsRate:
            let num = pts.reduce(0) { $0 + $1.bbsCount }
            let den = pts.reduce(0) { $0 + $1.validResultCount }
            return den > 0 ? (Double(num) / Double(den)) * 100.0 : nil
        }
    }

    private var trendSummaryText: String {
        let pts = filteredTrendPoints
        let totalShaves = pts.reduce(0) { $0 + $1.count }
        switch trendMetric {
        case .frequency:
            let avg = pts.isEmpty ? 0 : Double(totalShaves) / Double(pts.count)
            return L10n.t(
                "区间共 \(totalShaves) 次 · 月均 \(String(format: "%.1f", avg)) 次",
                "\(totalShaves) shaves · \(String(format: "%.1f", avg))/mo avg"
            )
        case .painlessRate:
            let num = pts.reduce(0) { $0 + $1.painlessCount }
            let den = pts.reduce(0) { $0 + $1.validIrritationCount }
            guard den > 0 else { return L10n.t("区间无有效肤感样本", "No comfort records in range") }
            let pct = Int((Double(num) / Double(den) * 100.0).rounded())
            return L10n.t("区间整体无痛率 \(pct)%（\(num)/\(den) 有效样本）", "Range painless rate \(pct)% (\(num)/\(den))")
        case .bbsRate:
            let num = pts.reduce(0) { $0 + $1.bbsCount }
            let den = pts.reduce(0) { $0 + $1.validResultCount }
            guard den > 0 else { return L10n.t("区间无有效净度样本", "No result records in range") }
            let pct = Int((Double(num) / Double(den) * 100.0).rounded())
            return L10n.t("区间整体 BBS 率 \(pct)%（\(num)/\(den) 有效样本）", "Range BBS rate \(pct)% (\(num)/\(den))")
        }
    }

    // MARK: - 第二行数据（环状图 & 柱状图维度映射）

    private func donutData(for dimension: DonutDimension) -> [SliceDatum] {
        switch dimension {
        case .razorType:
            return groupedGearCounts(category: .razor) { $0.razorType?.groupLabel ?? L10n.t("未分类", "Other") }
        case .razorMaterial:
            return groupedGearCounts(category: .razor, limit: 8) { $0.material.map(L10n.materialDisplay) ?? L10n.t("未标注", "Unknown") }
        case .plateType:
            return groupedGearCounts(category: .razor) { $0.plateType?.displayName ?? L10n.t("未标注", "Unknown") }
        case .bladeType:
            return groupedGearCounts(category: .blade) { $0.bladeType?.displayName ?? L10n.t("未标注", "Unknown") }
        case .brushMaterial:
            return groupedGearCounts(category: .brush) { b in
                var label = b.brushMaterial?.displayName ?? L10n.t("未标注", "Unknown")
                if b.brushMaterial == .badger, let tr = b.badgerTreatment {
                    label = "\(b.brushMaterial!.displayName) · \(tr.displayName)"
                }
                return label
            }
        case .brushKnotSize:
            return groupedGearCounts(category: .brush, limit: 8) { ($0.knotSize?.isEmpty == false) ? $0.knotSize! : L10n.t("未标注", "Unknown") }
        case .shaveResult:
            return snapshot.resultDistribution.map { SliceDatum(id: $0.name, label: $0.name, count: $0.count) }
        case .lathering:
            return snapshot.latheringDistribution.map { SliceDatum(id: $0.name, label: $0.name, count: $0.count) }
        case .loading:
            return snapshot.loadingDistribution.map { SliceDatum(id: $0.name, label: $0.name, count: $0.count) }
        case .passStructure:
            return snapshot.passStructureDistribution.map { SliceDatum(id: $0.name, label: $0.name, count: $0.count) }
        }
    }

    private func groupedGearCounts(
        category: GearCategory,
        limit: Int? = nil,
        labelBuilder: (GearItem) -> String
    ) -> [SliceDatum] {
        var map: [String: Int] = [:]
        for item in store.gearItems(for: category) where item.count > 0 {
            map[labelBuilder(item), default: 0] += item.count
        }
        let sorted = map.map { SliceDatum(id: $0.key, label: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
        if let limit { return Array(sorted.prefix(limit)) }
        return sorted
    }

    private func barData(for dimension: BarDimension) -> [SliceDatum] {
        switch dimension {
        case .irritation:
            let map = snapshot.irritationCountsByLevel
            return IrritationLevel.allCases.map {
                SliceDatum(id: $0.rawValue, label: $0.displayName, count: map[$0] ?? 0)
            }
        case .result:
            return ShaveResult.allCases.map { r in
                let c = snapshot.resultDistribution.first(where: { $0.name == r.displayName })?.count ?? 0
                return SliceDatum(id: r.rawValue, label: r.displayName, count: c)
            }
        case .weekday:
            return snapshot.weekdayDistribution.map { SliceDatum(id: $0.name, label: $0.name, count: $0.count) }
        case .interval:
            return snapshot.intervalBucketDistribution.map { SliceDatum(id: $0.name, label: $0.name, count: $0.count) }
        case .habitComfort:
            return snapshot.habitComfortStats
                .filter { $0.validIrritationCount > 0 }
                .map { stat in
                    let pct = Int(((stat.painlessRate ?? 0) * 100.0).rounded())
                    return SliceDatum(
                        id: stat.id,
                        label: stat.label,
                        count: pct,
                        valueLabel: "\(pct)% (n=\(stat.validIrritationCount))"
                    )
                }
        }
    }

    // MARK: - 第三行双 TOP 10 榜数据

    private var brandRankingItems: [SliceDatum] {
        var map: [String: (uses: Int, owned: Int)] = [:]
        let categories: [GearCategory]
        switch brandRankingScope {
        case .allCombined:
            categories = GearCategory.allCases
        case .category(let cat):
            categories = [cat]
        }
        for cat in categories {
            for group in store.brandGroups(for: cat) {
                var cur = map[group.brand] ?? (0, 0)
                cur.uses += group.totalUses
                cur.owned += group.items.filter { $0.status != .wishlist }.count
                map[group.brand] = cur
            }
        }
        return map.compactMap { brand, val -> SliceDatum? in
            let score = brandRankingMetric == .uses ? val.uses : val.owned
            guard score > 0 else { return nil }
            let unit = brandRankingMetric == .uses
                ? L10n.t("\(score) 次", "\(score)x")
                : L10n.t("\(score) 件", "\(score)")
            return SliceDatum(id: brand, label: L10n.brandDisplay(brand), count: score, valueLabel: unit)
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.label < $1.label }
        .prefix(10)
        .map { $0 }
    }

    private var rightRankingItems: [SliceDatum] {
        switch rightRankingMode {
        case .mostUsed(let cat):
            return store.gearItems(for: cat)
                .filter { $0.count > 0 }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.lastUsedDate > $1.lastUsedDate }
                .prefix(10)
                .map { item in
                    SliceDatum(
                        id: item.id,
                        label: item.canonicalDisplayName,
                        count: item.count,
                        valueLabel: L10n.t("\(item.count) 次", "\(item.count)x")
                    )
                }

        case .dustGathering:
            // 按去重日历日计算距今天数；从未使用（无 lastUsedDate）的在用装备单列排后或清晰标注
            let cal = Calendar.current
            let today = cal.startOfDay(for: Date())
            var activeItems: [GearItem] = []
            for cat in GearCategory.allCases {
                activeItems.append(contentsOf: store.gearItems(for: cat).filter(\.isEligibleForNeglectedRanking))
            }
            var usedWithDays: [(item: GearItem, days: Int)] = []
            var neverUsed: [GearItem] = []
            for item in activeItems {
                if let date = JournalDateFormatter.isoDay.date(from: item.lastUsedDate) {
                    let days = max(0, cal.dateComponents([.day], from: cal.startOfDay(for: date), to: today).day ?? 0)
                    usedWithDays.append((item, days))
                } else {
                    neverUsed.append(item)
                }
            }
            usedWithDays.sort { $0.days != $1.days ? $0.days > $1.days : $0.item.name < $1.item.name }
            let maxDays = max(1, usedWithDays.first?.days ?? 1)
            var result: [SliceDatum] = usedWithDays.prefix(10).map { pair in
                SliceDatum(
                    id: pair.item.id,
                    label: pair.item.canonicalDisplayName,
                    count: pair.days,
                    valueLabel: L10n.t("\(pair.days) 天", "\(pair.days)d"),
                    subtitle: pair.item.lastUsedDate
                )
            }
            if result.count < 10 {
                for unused in neverUsed.prefix(10 - result.count) {
                    result.append(SliceDatum(
                        id: "never|\(unused.id)",
                        label: unused.canonicalDisplayName,
                        count: maxDays,
                        valueLabel: L10n.t("从未使用", "Never")
                    ))
                }
            }
            return result

        case .highestPainlessRazor:
            return snapshot.razorComfortStats
                .filter { $0.validIrritationCount >= 3 }
                .sorted { a, b in
                    let ra = a.painlessRate ?? 0
                    let rb = b.painlessRate ?? 0
                    if abs(ra - rb) > 0.001 { return ra > rb }
                    return a.validIrritationCount > b.validIrritationCount
                }
                .prefix(10)
                .map { st in
                    let pct = Int(((st.painlessRate ?? 0) * 100.0).rounded())
                    return SliceDatum(
                        id: st.id,
                        label: st.displayName,
                        count: pct,
                        valueLabel: "\(pct)% (n=\(st.validIrritationCount))"
                    )
                }

        case .highestBBSRazor:
            return snapshot.razorComfortStats
                .filter { $0.validResultCount >= 3 }
                .sorted { a, b in
                    let ra = a.bbsRate ?? 0
                    let rb = b.bbsRate ?? 0
                    if abs(ra - rb) > 0.001 { return ra > rb }
                    return a.validResultCount > b.validResultCount
                }
                .prefix(10)
                .map { st in
                    let pct = Int(((st.bbsRate ?? 0) * 100.0).rounded())
                    return SliceDatum(
                        id: st.id,
                        label: st.displayName,
                        count: pct,
                        valueLabel: "\(pct)% (n=\(st.validResultCount))"
                    )
                }

        case .razorMaterials:
            return groupedGearCounts(category: .razor, limit: 10) { $0.material.map(L10n.materialDisplay) ?? L10n.t("未标注", "Unknown") }

        case .brushKnotSizes:
            return groupedGearCounts(category: .brush, limit: 10) { ($0.knotSize?.isEmpty == false) ? $0.knotSize! : L10n.t("未标注", "Unknown") }

        case .brushHandleBrands:
            var map: [String: Int] = [:]
            for b in store.gearItems(for: .brush) where b.count > 0 {
                let hb = (b.handleBrand?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                    ? L10n.brandDisplay(b.handleBrand!)
                    : L10n.brandDisplay(b.brand)
                map[hb, default: 0] += b.count
            }
            return map.map { SliceDatum(id: $0.key, label: $0.key, count: $0.value) }
                .sorted { $0.count > $1.count }
                .prefix(10)
                .map { $0 }
        }
    }

    // MARK: - 第四行搭配与刀片寿命数据

    private var comboRazorMenuModel: ComboRazorMenuModel {
        ComboRazorMenuBuilder.build(
            comboStats: snapshot.comboStats,
            razorComfortStats: snapshot.razorComfortStats,
            catalog: store.catalogSnapshot,
            sortMode: comboRazorSortMode
        )
    }

    private var filteredComboRanking: [RazorBladeComboStat] {
        var base = snapshot.comboStats
        if let razorID = selectedComboRazorIdentity {
            base = base.filter { $0.razorIdentity == razorID }
        }
        switch comboFilter {
        case .best:
            return base
                .filter { $0.validIrritationCount >= 2 || ($0.validIrritationCount == 0 && $0.validResultCount >= 2) }
                .sorted { a, b in
                    if abs(a.comfortScore - b.comfortScore) > 0.05 { return a.comfortScore > b.comfortScore }
                    return a.uses > b.uses
                }
        case .warning:
            return base
                .filter { $0.stingingCount > 0 || ($0.mildCount > 0 && $0.painlessCount == 0 && $0.validIrritationCount > 0) }
                .sorted { a, b in
                    if a.stingingCount != b.stingingCount { return a.stingingCount > b.stingingCount }
                    return a.stingingRate > b.stingingRate
                }
        case .mostUsed:
            return base
        }
    }

    private var sortedBladeLongevity: [BladeLongevityStat] {
        let all = snapshot.bladeLongevityStats
        switch bladeSortMode {
        case .avgLongevity:
            return all.sorted { a, b in
                let hasA = a.avgCompletedCycleUses != nil
                let hasB = b.avgCompletedCycleUses != nil
                if hasA != hasB { return hasA }
                let va = a.avgCompletedCycleUses ?? a.avgCycleUses
                let vb = b.avgCompletedCycleUses ?? b.avgCycleUses
                if abs(va - vb) > 0.01 { return va > vb }
                return a.totalShaves > b.totalShaves
            }
        case .totalShaves:
            return all.sorted { $0.totalShaves > $1.totalShaves }
        case .maxSingle:
            return all.sorted { a, b in
                if a.maxUseCount != b.maxUseCount { return a.maxUseCount > b.maxUseCount }
                return a.totalShaves > b.totalShaves
            }
        }
    }

    // MARK: - 主视图

    var body: some View {
        let _ = store.language
        if entries.isEmpty {
            VStack {
                Spacer(minLength: 0)
                ContentUnavailableView(
                    L10n.t("暂无统计数据", "No Statistics Yet"),
                    systemImage: "chart.xyaxis.line",
                    description: Text(L10n.t("记录第一篇 SOTD 或同步备忘录后将自动生成图表", "Log your first SOTD or sync Apple Notes to see insights"))
                )
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 顶部标题 + AI 复盘按钮
                    HStack(alignment: .center) {
                        Text(L10n.t("数据统计", "Statistics"))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                        Spacer()
                        Button {
                            Task { await runAIDiagnosis() }
                        } label: {
                            HStack(spacing: 6) {
                                if isGeneratingDiagnosis { ProgressView().controlSize(.small) }
                                Label(
                                    isGeneratingDiagnosis ? L10n.t("分析中...", "Analyzing...") : L10n.t("生成 AI 复盘", "AI Review"),
                                    systemImage: "sparkles"
                                )
                                .font(.system(size: 14.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ShaveTheme.accent)
                        .disabled(isGeneratingDiagnosis)
                    }

                    if let notice = diagnosisNotice {
                        HStack(spacing: 10) {
                            Image(systemName: "info.circle.fill")
                                .foregroundStyle(ShaveTheme.amber)
                            Text(notice)
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button { diagnosisNotice = nil } label: {
                                Image(systemName: "xmark")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 11).fill(ShaveTheme.cardBackground(scheme)))
                        .overlay(RoundedRectangle(cornerRadius: 11).stroke(ShaveTheme.amber.opacity(0.45), lineWidth: 1))
                    }

                    if !diagnosisText.isEmpty {
                        SectionCard {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 8) {
                                    Label(L10n.t("AI 个人湿剃复盘诊断", "AI Personal Shave Diagnosis"), systemImage: "sparkles")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(ShaveTheme.accent)
                                    if !diagnosisModel.isEmpty {
                                        TagPill(text: diagnosisModel, neutral: true)
                                    }
                                    Spacer()
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(diagnosisText, forType: .string)
                                        store.showToast(L10n.t("已复制 AI 复盘报告", "Copied AI review to clipboard"), isLoading: false)
                                    } label: {
                                        Label(L10n.t("复制", "Copy"), systemImage: "doc.on.doc")
                                            .font(.system(size: 13.5))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)

                                    Button {
                                        Task { await runAIDiagnosis() }
                                    } label: {
                                        Label(L10n.t("重新生成", "Regenerate"), systemImage: "arrow.clockwise")
                                            .font(.system(size: 13.5))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(isGeneratingDiagnosis)
                                }

                                Text(diagnosisText)
                                    .font(.system(size: 15))
                                    .lineSpacing(4.5)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                        }
                    }

                    // 顶部 KPI 概览
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: contentWidth >= 780 ? 5 : (contentWidth >= 520 ? 3 : 2)),
                        spacing: 16
                    ) {
                        KPICard(title: L10n.t("总刮剃", "Total Shaves"), value: "\(entries.count)")
                        KPICard(
                            title: L10n.t("BBS 率", "BBS Rate"),
                            value: snapshot.validResultCount > 0 ? "\(Int((snapshot.bbsRate * 100).rounded()))%" : "—",
                            footnote: snapshot.validResultCount > 0 ? "n=\(snapshot.validResultCount)" : nil
                        )
                        KPICard(
                            title: L10n.t("无痛率", "Painless Rate"),
                            value: snapshot.validIrritationCount > 0 ? "\(Int((snapshot.painlessRate * 100).rounded()))%" : "—",
                            footnote: snapshot.validIrritationCount > 0 ? "n=\(snapshot.validIrritationCount)" : nil
                        )
                        KPICard(
                            title: L10n.t("平均间隔", "Avg Interval"),
                            value: snapshot.avgIntervalDays > 0
                                ? String(format: L10n.isEnglish ? "%.1f d" : "%.1f 天", snapshot.avgIntervalDays)
                                : "—"
                        )
                        KPICard(title: L10n.t("剃须刀", "Razors"), value: "\(store.gearItems(for: .razor).filter { $0.status != .wishlist }.count)")
                    }

                    // 第一行（全宽）：股票大盘风纯折线趋势图（删掉活跃热力图）
                    GearUsageDashboard(catalog: store.catalogSnapshot, width: contentWidth - 52)
                    trendLineSection

                    // 第二行（响应式：宽屏三列 / 半屏两环+一柱 / 窄屏单列）
                    secondRowSection

                    // 第三行：双 TOP 10 排行榜
                    thirdRowSection

                    // 第四行：刀+刀片搭配 & 刀片寿命
                    fourthRowSection
                }
                .padding(26)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { contentWidth = geo.size.width }
                            .onChange(of: geo.size.width) { _, w in contentWidth = w }
                    }
                )
            }
        }
    }

    // MARK: - 第一行：全宽纯折线大盘图

    private var trendLineSection: some View {
        let plotPoints = trendPlotPoints
        let avgValue = trendAverageValue
        let hoveredPoint = hoveredTrendMonth.flatMap { m in plotPoints.first(where: { $0.monthLabel == m }) }
        let lineColor: Color = {
            switch trendMetric {
            case .frequency: return ShaveTheme.accent
            case .painlessRate: return ShaveTheme.forest
            case .bbsRate: return ShaveTheme.slate
            }
        }()

        return SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        trendHeaderLeft(hoveredPoint: hoveredPoint)
                        Spacer(minLength: 8)
                        trendControls
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        trendHeaderLeft(hoveredPoint: hoveredPoint)
                        trendControls
                    }
                }

                if plotPoints.isEmpty {
                    Text(L10n.t("暂无趋势数据", "No trend data"))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(height: 220)
                } else {
                    Chart {
                        if let avgValue {
                            RuleMark(y: .value("Avg", avgValue))
                                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                                .foregroundStyle(Color.secondary.opacity(0.45))
                        }

                        ForEach(plotPoints) { pt in
                            if let val = pt.numericValue {
                                AreaMark(
                                    x: .value("Month", pt.monthLabel),
                                    y: .value("Value", val),
                                    series: .value("Seg", pt.segmentID)
                                )
                                .interpolationMethod(.monotone)
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [lineColor.opacity(0.22), lineColor.opacity(0.01)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )

                                LineMark(
                                    x: .value("Month", pt.monthLabel),
                                    y: .value("Value", val),
                                    series: .value("Seg", pt.segmentID)
                                )
                                .interpolationMethod(.monotone)
                                .foregroundStyle(lineColor)
                                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))

                                PointMark(
                                    x: .value("Month", pt.monthLabel),
                                    y: .value("Value", val)
                                )
                                .foregroundStyle(hoveredTrendMonth == pt.monthLabel ? Color.primary : lineColor)
                                .symbolSize(hoveredTrendMonth == pt.monthLabel ? 64 : 32)
                            }
                        }

                        if let hovered = hoveredPoint {
                            RuleMark(x: .value("Hover", hovered.monthLabel))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                .foregroundStyle(Color.secondary.opacity(0.5))
                        }
                    }
                    .chartXSelection(value: $hoveredTrendMonth)
                    .chartYScale(domain: 0...(trendMetric == .frequency ? max(4.0, Double((plotPoints.map(\.raw.count).max() ?? 4) + 2)) : 100.0))
                    .chartYAxis {
                        AxisMarks(position: .leading) { val in
                            AxisGridLine()
                            AxisValueLabel {
                                if let d = val.as(Double.self) {
                                    Text(trendMetric == .frequency ? "\(Int(d))" : "\(Int(d))%")
                                        .font(.system(size: 12, design: .monospaced))
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: min(plotPoints.count, 12))) { val in
                            AxisValueLabel {
                                if let s = val.as(String.self) {
                                    Text(s)
                                        .font(.system(size: 12, design: .monospaced))
                                }
                            }
                        }
                    }
                    .frame(height: 240)
                }
            }
        }
    }

    @ViewBuilder
    private func trendHeaderLeft(hoveredPoint: TrendPlotPoint?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(trendMetric.label)
                .font(.system(size: 17.5, weight: .semibold))
            if let hp = hoveredPoint {
                let painlessText = hp.raw.painlessRate.map { "\(Int(($0 * 100).rounded()))% (n=\(hp.raw.validIrritationCount))" } ?? "—"
                let bbsText = hp.raw.bbsRate.map { "\(Int(($0 * 100).rounded()))% (n=\(hp.raw.validResultCount))" } ?? "—"
                Text(L10n.t(
                    "\(hp.month)：\(hp.raw.count) 次 · 无痛 \(painlessText) · BBS \(bbsText)",
                    "\(hp.month): \(hp.raw.count) shaves · Painless \(painlessText) · BBS \(bbsText)"
                ))
                .font(.system(size: 13.5, weight: .medium, design: .monospaced))
                .foregroundStyle(ShaveTheme.accent)
            } else {
                Text(trendSummaryText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var trendControls: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(TrendMetric.allCases) { metric in
                    Button {
                        trendMetric = metric
                    } label: {
                        if trendMetric == metric {
                            Label(metric.label, systemImage: "checkmark")
                        } else {
                            Text(metric.label)
                        }
                    }
                }
            } label: {
                DropdownPillLabel(title: trendMetric.label)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Picker("Range", selection: $trendRange) {
                ForEach(TrendRange.allCases) { r in
                    Text(r.label).tag(r)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 310)
        }
    }

    // MARK: - 第二行：双自由环状图 + 自由柱状图（响应式 3 列 → 2+1 → 1 列）

    @ViewBuilder
    private var secondRowSection: some View {
        if contentWidth >= 960 {
            HStack(alignment: .top, spacing: 18) {
                donutCard(selection: $leftDonutDimension)
                donutCard(selection: $middleDonutDimension)
                barCard
            }
        } else if contentWidth >= 620 {
            VStack(spacing: 18) {
                HStack(alignment: .top, spacing: 18) {
                    donutCard(selection: $leftDonutDimension)
                    donutCard(selection: $middleDonutDimension)
                }
                barCard
            }
        } else {
            VStack(spacing: 18) {
                donutCard(selection: $leftDonutDimension)
                donutCard(selection: $middleDonutDimension)
                barCard
            }
        }
    }

    private func donutCard(selection: Binding<DonutDimension>) -> some View {
        let data = donutData(for: selection.wrappedValue)
        let total = data.reduce(0) { $0 + $1.count }
        let palette: [Color] = [
            ShaveTheme.accent, ShaveTheme.forest, ShaveTheme.amber,
            ShaveTheme.slate, ShaveTheme.crimson,
            Color(red: 0.48, green: 0.42, blue: 0.68),
            Color(red: 0.24, green: 0.56, blue: 0.54),
            Color(red: 0.64, green: 0.46, blue: 0.30)
        ]

        return SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(selection.wrappedValue.label)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Menu {
                        ForEach(DonutDimension.allCases) { dim in
                            Button {
                                selection.wrappedValue = dim
                            } label: {
                                if selection.wrappedValue == dim {
                                    Label(dim.label, systemImage: "checkmark")
                                } else {
                                    Text(dim.label)
                                }
                            }
                        }
                    } label: {
                        DropdownPillLabel(title: L10n.t("切换", "View"))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                if data.isEmpty || total == 0 {
                    Text(L10n.t("暂无该维度数据", "No data for this dimension"))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
                } else {
                    ZStack {
                        Chart(Array(data.enumerated()), id: \.element.id) { idx, item in
                            SectorMark(
                                angle: .value("Count", item.count),
                                innerRadius: .ratio(0.58),
                                angularInset: 2
                            )
                            .cornerRadius(4)
                            .foregroundStyle(palette[idx % palette.count])
                        }
                        .chartLegend(.hidden)
                        .frame(height: 172)

                        VStack(spacing: 2) {
                            Text("\(total)")
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                            Text(L10n.t("总计", "Total"))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(data.prefix(6).enumerated()), id: \.element.id) { idx, item in
                            let pct = Int((Double(item.count) / Double(total) * 100.0).rounded())
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(palette[idx % palette.count])
                                    .frame(width: 8.5, height: 8.5)
                                Text(item.label)
                                    .font(.system(size: 13.5))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text("\(item.count) · \(pct)%")
                                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var barCard: some View {
        let data = barData(for: rightBarDimension)
        let isPercentage = rightBarDimension == .habitComfort

        return SectionCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(rightBarDimension.label)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Menu {
                        ForEach(BarDimension.allCases) { dim in
                            Button {
                                rightBarDimension = dim
                            } label: {
                                if rightBarDimension == dim {
                                    Label(dim.label, systemImage: "checkmark")
                                } else {
                                    Text(dim.label)
                                }
                            }
                        }
                    } label: {
                        DropdownPillLabel(title: L10n.t("切换", "View"))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }

                if data.isEmpty {
                    Text(L10n.t("暂无该维度数据", "No data for this dimension"))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
                } else if rightBarDimension == .habitComfort {
                    // 习惯对照采用横向清晰条形图，完整显示每个习惯的样本量 n 与无痛率（含未知项）
                    HorizontalRankingBarList(
                        items: data,
                        barColor: ShaveTheme.forest,
                        fixedMaxValue: 100,
                        labelWidth: 96,
                        valueWidth: 96
                    )
                } else {
                    Chart(data) { item in
                        BarMark(
                            x: .value("Label", item.label),
                            y: .value("Count", item.count)
                        )
                        .foregroundStyle(colorForBarItem(item, dimension: rightBarDimension).gradient)
                        .cornerRadius(7)
                        .annotation(position: .top) {
                            Text(isPercentage ? "\(item.count)%" : "\(item.count)")
                                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartXAxis {
                        AxisMarks { val in
                            AxisValueLabel {
                                if let s = val.as(String.self) {
                                    Text(s).font(.system(size: 12.5))
                                }
                            }
                        }
                    }
                    .frame(height: 248)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - 第三行：双 TOP 10 排行

    private var thirdRowSection: some View {
        let twoCol = contentWidth >= 780
        let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: twoCol ? 2 : 1)

        return LazyVGrid(columns: columns, spacing: 18) {
            SectionCard {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            Text(L10n.t("品牌 TOP 10", "Top Brands"))
                                .font(.system(size: 17, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            brandRankingControls
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.t("品牌 TOP 10", "Top Brands"))
                                .font(.system(size: 17, weight: .semibold))
                            brandRankingControls
                        }
                    }

                    HorizontalRankingBarList(
                        items: brandRankingItems,
                        barColor: ShaveTheme.accent,
                        labelWidth: 126,
                        valueWidth: 58
                    )
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }

            SectionCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Text(rightRankingMode.label)
                            .font(.system(size: 17, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Menu {
                            Menu(L10n.t("最常用单品", "Most Used Gear")) {
                                ForEach(GearCategory.allCases) { cat in
                                    Button(cat.displayName) { rightRankingMode = .mostUsed(cat) }
                                }
                            }
                            Divider()
                            Button(L10n.t("吃灰最久（在用）", "Most Neglected (Active)")) {
                                rightRankingMode = .dustGathering
                            }
                            Button(L10n.t("高无痛率剃须刀 (n≥3)", "Highest Painless Razors (n≥3)")) {
                                rightRankingMode = .highestPainlessRazor
                            }
                            Button(L10n.t("高 BBS 率剃须刀 (n≥3)", "Highest BBS Razors (n≥3)")) {
                                rightRankingMode = .highestBBSRazor
                            }
                            Divider()
                            Button(L10n.t("剃须刀材质", "Razor Materials")) { rightRankingMode = .razorMaterials }
                            Button(L10n.t("剃须刷结径", "Brush Knot Sizes")) { rightRankingMode = .brushKnotSizes }
                            Button(L10n.t("剃须刷柄品牌", "Brush Handle Brands")) { rightRankingMode = .brushHandleBrands }
                        } label: {
                            DropdownPillLabel(title: L10n.t("维度", "Rank By"))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    if rightRankingMode == .highestPainlessRazor || rightRankingMode == .highestBBSRazor {
                        Text(L10n.t(
                            "仅纳入单把剃须刀可明确归因且对应有效样本 ≥ 3 的记录。",
                            "Includes only single-razor attributable entries with ≥ 3 valid evaluations."
                        ))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    }

                    HorizontalRankingBarList(
                        items: rightRankingItems,
                        barColor: rightRankingColor,
                        fixedMaxValue: (rightRankingMode == .highestPainlessRazor || rightRankingMode == .highestBBSRazor) ? 100 : nil,
                        labelWidth: 136,
                        valueWidth: (rightRankingMode == .highestPainlessRazor || rightRankingMode == .highestBBSRazor) ? 94 : 68
                    )
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private var brandRankingControls: some View {
        HStack(spacing: 8) {
            Menu {
                Button(L10n.t("全器材综合", "All Gear")) {
                    brandRankingScope = .allCombined
                }
                Divider()
                ForEach(GearCategory.allCases) { cat in
                    Button(cat.displayName) {
                        brandRankingScope = .category(cat)
                    }
                }
            } label: {
                DropdownPillLabel(title: brandRankingScope.label)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Picker("Metric", selection: $brandRankingMetric) {
                ForEach(BrandRankingMetric.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 146)
        }
    }

    private var rightRankingColor: Color {
        switch rightRankingMode {
        case .dustGathering: return ShaveTheme.amber
        case .highestPainlessRazor, .highestBBSRazor, .razorMaterials: return ShaveTheme.forest
        default: return ShaveTheme.slate
        }
    }

    // MARK: - 第四行：刀+刀片搭配 & 刀片寿命

    private var fourthRowSection: some View {
        let twoCol = contentWidth >= 780
        let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: twoCol ? 2 : 1)
        let allCombos = filteredComboRanking
        let visibleCombos = expandAllCombos ? allCombos : Array(allCombos.prefix(8))
        let allBlades = sortedBladeLongevity
        let visibleBlades = expandAllBlades ? allBlades : Array(allBlades.prefix(8))

        return LazyVGrid(columns: columns, spacing: 18) {
            SectionCard {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            Text(L10n.t("刀 + 刀片搭配", "Razor + Blade Combos"))
                                .font(.system(size: 17, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            comboControls
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.t("刀 + 刀片搭配", "Razor + Blade Combos"))
                                .font(.system(size: 17, weight: .semibold))
                            comboControls
                        }
                    }

                    if visibleCombos.isEmpty {
                        Text(L10n.t("暂无符合条件的搭配记录", "No matching combo data"))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 20)
                    } else {
                        VStack(spacing: 9) {
                            ForEach(Array(visibleCombos.enumerated()), id: \.element.id) { idx, stat in
                                let fullComboTitle = "\(stat.razorDisplayName) + \(stat.bladeName)"
                                HStack(spacing: 10) {
                                    Text("#\(idx + 1)")
                                        .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(fullComboTitle)
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .help(fullComboTitle)
                                        Text(comboDetailSummary(stat))
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    HStack(spacing: 5) {
                                        TagPill(
                                            text: stat.optionalBBSRate.map { "BBS \(Int(($0 * 100).rounded()))%" } ?? "BBS —",
                                            color: ShaveTheme.forest,
                                            neutral: stat.optionalBBSRate == nil
                                        )
                                        TagPill(
                                            text: stat.optionalPainlessRate.map {
                                                L10n.t("无痛 \(Int(($0 * 100).rounded()))%", "\(Int(($0 * 100).rounded()))%")
                                            } ?? L10n.t("无痛 —", "—"),
                                            color: stat.stingingCount > 0 ? ShaveTheme.crimson : ShaveTheme.accent,
                                            neutral: stat.optionalPainlessRate == nil
                                        )
                                        Button {
                                            onSeedSetup(SetupSeedRequest(
                                                razorIdentity: stat.razorIdentity,
                                                bladeIdentity: stat.bladeIdentity,
                                                displayTitle: fullComboTitle
                                            ))
                                        } label: {
                                            Image(systemName: "arrow.up.forward.square")
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(ShaveTheme.accent)
                                                .padding(4)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help(L10n.t("带入「今日配装」并锁定此搭配", "Send to Today's Setup & Lock"))
                                    }
                                    .fixedSize()
                                }
                                .padding(.horizontal, 13)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(ShaveTheme.subtleSurface(scheme)))
                            }
                        }

                        if allCombos.count > 8 {
                            Button {
                                expandAllCombos.toggle()
                            } label: {
                                Text(expandAllCombos
                                     ? L10n.t("收起列表", "Show Less")
                                     : L10n.t("展开全部（共 \(allCombos.count) 组）", "Show All (\(allCombos.count))"))
                                    .font(.system(size: 13.5, weight: .medium))
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }

            SectionCard {
                VStack(alignment: .leading, spacing: 14) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            bladeLongevityHeaderLeft
                            Spacer(minLength: 6)
                            bladeSortMenu
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            bladeLongevityHeaderLeft
                            bladeSortMenu
                        }
                    }

                    if visibleBlades.isEmpty {
                        Text(L10n.t("暂无数据", "No data"))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 20)
                    } else {
                        VStack(spacing: 9) {
                            ForEach(visibleBlades) { b in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(b.bladeName)
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .help(b.bladeName)
                                        Text(bladeSubline(b))
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    VStack(alignment: .trailing, spacing: 4) {
                                        if let completedAvg = b.avgCompletedCycleUses {
                                            Text(String(format: L10n.isEnglish ? "%.1f / blade (%d)" : "均 %.1f 次 · %d 轮", completedAvg, b.completedCycleCount))
                                                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(ShaveTheme.accent)
                                        } else if let cur = b.inProgressUseCount {
                                            Text(L10n.t("在用第 \(cur) 次", "Active: #\(cur)"))
                                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text(L10n.t("无完整轮次", "Unbounded"))
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(.secondary)
                                        }

                                        if let pRate = b.painlessRate {
                                            Text(L10n.t(
                                                "无痛 \(Int((pRate * 100).rounded()))% (n=\(b.validIrritationCount))",
                                                "Painless \(Int((pRate * 100).rounded()))% (n=\(b.validIrritationCount))"
                                            ))
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(ShaveTheme.forest)
                                        } else {
                                            Text(L10n.t("无痛 —", "Painless —"))
                                                .font(.system(size: 12, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .fixedSize()
                                }
                                .padding(.horizontal, 13)
                                .padding(.vertical, 10)
                                .background(RoundedRectangle(cornerRadius: 10).fill(ShaveTheme.subtleSurface(scheme)))
                            }
                        }

                        if allBlades.count > 8 {
                            Button {
                                expandAllBlades.toggle()
                            } label: {
                                Text(expandAllBlades
                                     ? L10n.t("收起列表", "Show Less")
                                     : L10n.t("展开全部（共 \(allBlades.count) 款）", "Show All (\(allBlades.count))"))
                                    .font(.system(size: 13.5, weight: .medium))
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private var comboControls: some View {
        let menuModel = comboRazorMenuModel
        let currentName = menuModel.allOptions.first(where: { $0.identity == selectedComboRazorIdentity })?.fullLabel
            ?? L10n.t("全部剃须刀", "All Razors")

        return HStack(spacing: 8) {
            Menu {
                Button {
                    selectedComboRazorIdentity = nil
                } label: {
                    if selectedComboRazorIdentity == nil {
                        Label(L10n.t("全部剃须刀", "All Razors"), systemImage: "checkmark")
                    } else {
                        Text(L10n.t("全部剃须刀", "All Razors"))
                    }
                }

                Divider()

                if !menuModel.recentTop5.isEmpty {
                    Section(L10n.t("最近用过", "Recently Used")) {
                        ForEach(menuModel.recentTop5) { opt in
                            comboRazorMenuItem(opt, includeBrand: true, includeMetricHint: false)
                        }
                    }
                }

                Menu {
                    ForEach(ComboRazorSortMode.allCases) { mode in
                        Button {
                            comboRazorSortMode = mode
                        } label: {
                            if comboRazorSortMode == mode {
                                Label(mode.label, systemImage: "checkmark")
                            } else {
                                Text(mode.label)
                            }
                        }
                    }
                } label: {
                    Label(
                        L10n.t("排序：\(comboRazorSortMode.label)", "Sort: \(comboRazorSortMode.label)"),
                        systemImage: "arrow.up.arrow.down"
                    )
                }

                Divider()

                ForEach(menuModel.activeBrandGroups) { group in
                    comboRazorBrandMenuEntry(group)
                }

                if !menuModel.inactiveBrandGroups.isEmpty {
                    Section(L10n.t("已出 / 停用", "Sold / Inactive")) {
                        ForEach(menuModel.inactiveBrandGroups) { group in
                            comboRazorBrandMenuEntry(group)
                        }
                    }
                }
            } label: {
                DropdownPillLabel(
                    title: currentName,
                    active: selectedComboRazorIdentity != nil,
                    maxWidth: 145
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Picker("Mode", selection: $comboFilter) {
                ForEach(ComboRankMode.allCases) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 235)
        }
    }

    @ViewBuilder
    private func comboRazorBrandMenuEntry(_ group: ComboRazorBrandGroup) -> some View {
        CascadingBrandEntry(brand: group.brand, items: group.options,
                            isInactive: { $0.isInactive },
                            selected: group.options.contains { $0.identity == selectedComboRazorIdentity }) { option, single in
            comboRazorMenuItem(option, includeBrand: single, includeMetricHint: true)
        }
    }

    private func comboRazorMenuItem(
        _ option: ComboRazorOption,
        includeBrand: Bool,
        includeMetricHint: Bool
    ) -> some View {
        let title = comboRazorItemLabel(option, includeBrand: includeBrand, includeMetricHint: includeMetricHint)
        return Button {
            selectedComboRazorIdentity = option.identity
        } label: {
            if selectedComboRazorIdentity == option.identity {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func comboRazorItemLabel(
        _ option: ComboRazorOption,
        includeBrand: Bool,
        includeMetricHint: Bool
    ) -> String {
        let base = includeBrand ? option.fullLabel : option.modelLabel
        var text = "\(base) (\(option.comboUses))"
        if includeMetricHint {
            switch comboRazorSortMode {
            case .painlessRate:
                if let rate = option.painlessRate {
                    text += " · \(Int((rate * 100).rounded()))%"
                }
            case .bbsRate:
                if let rate = option.bbsRate {
                    text += " · BBS \(Int((rate * 100).rounded()))%"
                }
            case .razorType:
                if let rt = option.razorType {
                    text += " · \(rt.shortLabel)"
                }
            case .uses, .recent, .nameAZ:
                break
            }
        }
        if !option.status.isDefaultNormal {
            text += " · \(option.status.displayName)"
        }
        return text
    }

    private var bladeLongevityHeaderLeft: some View {
        HStack(spacing: 8) {
            Text(L10n.t("刀片寿命", "Blade Longevity"))
                .font(.system(size: 17, weight: .semibold))
            TagPill(text: L10n.t("序号估算", "Est."), neutral: true)
                .help(L10n.t(
                    "仅汇总能识别 1st 起点与封口边界的完整轮次，缺起点、仍在用或并行混用记录单列说明，不含物理刀片编号",
                    "Only complete cycles starting at 1st with clear closure are averaged; active, unstarted, or parallel entries are listed separately."
                ))
        }
    }

    private var bladeSortMenu: some View {
        Menu {
            ForEach(BladeSortMode.allCases) { m in
                Button {
                    bladeSortMode = m
                } label: {
                    if bladeSortMode == m {
                        Label(m.label, systemImage: "checkmark")
                    } else {
                        Text(m.label)
                    }
                }
            }
        } label: {
            DropdownPillLabel(title: bladeSortMode.label)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func comboDetailSummary(_ stat: RazorBladeComboStat) -> String {
        if stat.validIrritationCount > 0 {
            return L10n.t(
                "共 \(stat.uses) 次 · 可归因肤感 \(stat.validIrritationCount)（无痛 \(stat.painlessCount) / 微痛 \(stat.mildCount) / 刺痛 \(stat.stingingCount)）",
                "\(stat.uses)x · n=\(stat.validIrritationCount) (Painless \(stat.painlessCount), Mild \(stat.mildCount), Sting \(stat.stingingCount))"
            )
        }
        return L10n.t("共 \(stat.uses) 次 · 暂无单组合肤感样本", "\(stat.uses)x · No attributable comfort record")
    }

    private func bladeSubline(_ b: BladeLongevityStat) -> String {
        var parts: [String] = [
            L10n.t("累计 \(b.totalShaves) 次", "\(b.totalShaves) shaves"),
            L10n.t("最高 \(b.maxUseCount) 次", "Max \(b.maxUseCount)")
        ]
        if let cur = b.inProgressUseCount, b.avgCompletedCycleUses != nil {
            parts.append(L10n.t("当前在用第 \(cur) 次", "Active #\(cur)"))
        }
        if b.unclosedOrAmbiguousCount > 0 {
            parts.append(L10n.t("另有 \(b.unclosedOrAmbiguousCount) 条未成轮", "\(b.unclosedOrAmbiguousCount) ungrouped"))
        }
        return parts.joined(separator: " · ")
    }

    private func runAIDiagnosis() async {
        guard store.aiConfig.isReady else {
            diagnosisNotice = L10n.t("请先在「外观与设置 → AI 识别接口」中启用并填写 API Key，即可生成个人湿剃复盘报告。", "Enable and configure your AI API key in Settings to generate a personal shave diagnosis.")
            return
        }

        isGeneratingDiagnosis = true
        diagnosisNotice = nil
        defer { isGeneratingDiagnosis = false }

        do {
            let summary = store.buildDiagnosisStatsSummary()
            let (report, model) = try await WebGearRecognizer.shared.generateShaveDiagnosis(
                statsSummary: summary,
                aiConfig: store.aiConfig
            )
            diagnosisText = report
            diagnosisModel = model
        } catch {
            diagnosisNotice = L10n.t("AI 复盘生成失败：\(error.localizedDescription)", "AI review failed: \(error.localizedDescription)")
        }
    }

    private func colorForBarItem(_ item: SliceDatum, dimension: BarDimension) -> Color {
        switch dimension {
        case .irritation:
            switch item.id {
            case "无痛": return ShaveTheme.forest
            case "微痛": return ShaveTheme.amber
            case "刺痛": return ShaveTheme.crimson
            default: return .secondary
            }
        case .result:
            return item.id == "BBS" ? ShaveTheme.forest : ShaveTheme.accent
        case .weekday:
            return ShaveTheme.accent
        case .interval:
            return ShaveTheme.slate
        case .habitComfort:
            return ShaveTheme.forest
        }
    }
}

private struct KPICard: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let value: String
    var footnote: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let footnote {
                    Text(footnote)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            Text(value)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(ShaveTheme.cardBackground(scheme)))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1))
    }
}

private struct HorizontalRankingBarList: View {
    @Environment(\.colorScheme) private var scheme
    let items: [StatsView.SliceDatum]
    let barColor: Color
    var fixedMaxValue: Int? = nil
    var labelWidth: CGFloat = 122
    var valueWidth: CGFloat = 52

    private var maxCount: Int {
        if let fixedMaxValue, fixedMaxValue > 0 { return fixedMaxValue }
        return max(1, items.map(\.count).max() ?? 1)
    }

    var body: some View {
        if items.isEmpty {
            Text(L10n.t("暂无数据", "No data"))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .center)
        } else {
            VStack(alignment: .leading, spacing: 11) {
                ForEach(items) { item in
                    let ratio = min(1.0, CGFloat(item.count) / CGFloat(maxCount))
                    HStack(spacing: 10) {
                        Text(item.label)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(width: labelWidth, alignment: .trailing)
                            .help(item.subtitle.map { "\(item.label) (\($0))" } ?? item.label)

                        GeometryReader { geo in
                            let trackWidth = max(0, geo.size.width)
                            let fillWidth = item.count > 0 ? max(8, trackWidth * ratio) : 0
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(ShaveTheme.subtleSurface(scheme))
                                    .frame(height: 13)
                                Capsule()
                                    .fill(barColor.opacity(0.84).gradient)
                                    .frame(width: fillWidth, height: 13)
                            }
                            .frame(maxHeight: .infinity, alignment: .center)
                        }
                        .frame(height: 20)

                        Text(item.valueLabel ?? "\(item.count)")
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(width: valueWidth, alignment: .trailing)
                    }
                }
            }
            .padding(.top, 4)
        }
    }
}

struct BrandMenuItems<Item> {
    let single: Item?
    let active: [Item]
    let inactive: [Item]

    init(_ items: [Item], isInactive: (Item) -> Bool) {
        single = items.count == 1 ? items.first : nil
        active = items.filter { !isInactive($0) }
        inactive = items.filter(isInactive)
    }
}

struct CascadingBrandEntry<Item: Identifiable, Row: View>: View {
    let brand: String
    let items: [Item]
    let isInactive: (Item) -> Bool
    let selected: Bool
    @ViewBuilder let row: (Item, Bool) -> Row

    var body: some View {
        let entries = BrandMenuItems(items, isInactive: isInactive)
        if let only = entries.single {
            row(only, true)
        } else {
            let title = "\(L10n.brandDisplay(brand)) (\(items.count))"
            Menu {
                ForEach(entries.active) { row($0, false) }
                if !entries.active.isEmpty && !entries.inactive.isEmpty { Divider() }
                ForEach(entries.inactive) { row($0, false) }
            } label: {
                if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
            }
        }
    }
}

struct GearChoiceMenu: View {
    let items: [GearItem]
    @Binding var sort: GearSortMode
    let onSelect: (GearItem) -> Void

    var body: some View {
        let recent = GearOrdering.sortItems(items.filter { !$0.lastUsedDate.isEmpty }, by: .recentlyUsed, prioritizeActive: false).prefix(5)
        let groups = GearOrdering.brandGroups(for: items, by: sort, prioritizeActive: true)
        if !recent.isEmpty {
            Section(L10n.t("最近用过", "Recently Used")) {
                ForEach(recent) { choice($0, includeBrand: true) }
            }
        }
        Menu(L10n.t("排序", "Sort")) {
            Picker(L10n.t("排序", "Sort"), selection: $sort) {
                ForEach([GearSortMode.usageCount, .recentlyUsed, .nameAZ, .specType], id: \.self) {
                    Text($0.label).tag($0)
                }
            }
        }
        Divider()
        let active = groups.filter { $0.items.contains { $0.status.searchPriority < 2 } }
        let inactive = groups.filter { $0.items.allSatisfy { $0.status.searchPriority >= 2 } }
        ForEach(active) { brandEntry($0) }
        if !active.isEmpty && !inactive.isEmpty { Divider() }
        ForEach(inactive) { brandEntry($0) }
    }

    private func brandEntry(_ group: BrandGroup) -> some View {
        CascadingBrandEntry(brand: group.brand, items: group.items, isInactive: { $0.status.searchPriority >= 2 }, selected: false) {
            choice($0, includeBrand: $1)
        }
    }

    private func choice(_ item: GearItem, includeBrand: Bool) -> some View {
        let name = includeBrand ? item.canonicalDisplayName : item.model
        let label = item.status.searchPriority >= 2 ? "\(name) · \(item.status.displayName)" : name
        return Button(label) { onSelect(item) }
    }
}
