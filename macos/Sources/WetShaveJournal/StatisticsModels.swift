import Foundation

// MARK: - 统计分析与衍生快照模型

struct RazorBladeComboStat: Identifiable, Hashable {
    var id: String { "\(razorIdentity.key)||\(bladeIdentity.key)" }
    var razorIdentity: GearIdentity
    var bladeIdentity: GearIdentity
    var razorBrand: String
    var razorName: String
    var razorSpecSuffix: String = ""
    var bladeBrand: String
    var bladeName: String
    var uses: Int
    var validResultCount: Int = 0
    var bbsCount: Int
    var validIrritationCount: Int = 0
    var painlessCount: Int
    var mildCount: Int
    var stingingCount: Int

    var razorDisplayName: String {
        razorSpecSuffix.isEmpty ? razorName : "\(razorName) (\(razorSpecSuffix))"
    }

    var optionalBBSRate: Double? {
        validResultCount > 0 ? Double(bbsCount) / Double(validResultCount) : nil
    }

    var optionalPainlessRate: Double? {
        validIrritationCount > 0 ? Double(painlessCount) / Double(validIrritationCount) : nil
    }

    var optionalStingingRate: Double? {
        validIrritationCount > 0 ? Double(stingingCount) / Double(validIrritationCount) : nil
    }

    /// 兼容访问（分母始终采用有效净度/肤感样本数，而非盲目除以总使用次数）
    var bbsRate: Double { optionalBBSRate ?? 0 }
    var painlessRate: Double { optionalPainlessRate ?? 0 }
    var stingingRate: Double { optionalStingingRate ?? 0 }

    var comfortScore: Double {
        guard validIrritationCount > 0 || validResultCount > 0 else { return 0 }
        let irrScore: Double
        if validIrritationCount > 0 {
            irrScore = (Double(painlessCount) * 1.0 + Double(mildCount) * 0.45 - Double(stingingCount) * 0.9) / Double(validIrritationCount)
        } else {
            irrScore = 0
        }
        let bbsBonus = validResultCount > 0 ? (Double(bbsCount) / Double(validResultCount)) * 0.4 : 0
        return max(0, min(1.4, irrScore + bbsBonus))
    }
}

/// 单品舒适度/净度统计（仅纳入单把刀/单款刀片可明确归因的日记记录，避免双刀同篇污染单品评价）
struct GearComfortStat: Identifiable, Hashable {
    var id: String { identity.key }
    var identity: GearIdentity
    var brand: String
    var displayName: String
    var attributableShaves: Int
    var validIrritationCount: Int
    var painlessCount: Int
    var validResultCount: Int
    var bbsCount: Int

    var painlessRate: Double? {
        validIrritationCount > 0 ? Double(painlessCount) / Double(validIrritationCount) : nil
    }

    var bbsRate: Double? {
        validResultCount > 0 ? Double(bbsCount) / Double(validResultCount) : nil
    }
}

struct BladeLongevityStat: Identifiable, Hashable {
    var id: String { identity.key }
    var identity: GearIdentity
    var brand: String
    var bladeName: String
    var totalShaves: Int
    var maxUseCount: Int
    /// 仅汇总能明确识别起点（1st）和结束边界的完整轮次均值；无完整轮次时为 nil
    var avgCompletedCycleUses: Double?
    /// 完整轮次数（明确由 1st 起步且后续出现新 1st 封口）
    var completedCycleCount: Int
    /// 当前仍在用的未封口轮次已用次数（若存在）
    var inProgressUseCount: Int?
    /// 缺少起点或并行使用无法归属的序号记录数
    var unclosedOrAmbiguousCount: Int
    /// 兼容展示值（优先完整轮次均值，其次进行中/最高序号估算）
    var avgCycleUses: Double
    /// 仅纳入单刀片可归因记录的有效肤感样本数与无痛次数
    var validIrritationCount: Int
    var painlessCount: Int
    /// 刀片平均寿命基于日记中记录的序号分段推算，不含物理刀片编号，UI 必须标注估算说明（S09）
    var isEstimated: Bool = true

    var painlessRate: Double? {
        validIrritationCount > 0 ? Double(painlessCount) / Double(validIrritationCount) : nil
    }
}

struct MonthlyShavePoint: Identifiable, Hashable {
    var id: String { month }
    var month: String
    var count: Int
    var validResultCount: Int = 0
    var bbsCount: Int = 0
    var validIrritationCount: Int = 0
    var painlessCount: Int = 0

    var bbsRate: Double? {
        validResultCount > 0 ? Double(bbsCount) / Double(validResultCount) : nil
    }

    var painlessRate: Double? {
        validIrritationCount > 0 ? Double(painlessCount) / Double(validIrritationCount) : nil
    }
}

struct DistributionSlice: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var count: Int
}

struct HabitComfortStat: Identifiable, Hashable {
    var id: String { "\(groupID)|\(bucket)" }
    var groupID: String
    var bucket: String
    var label: String
    var totalCount: Int
    var validIrritationCount: Int
    var painlessCount: Int

    var painlessRate: Double? {
        validIrritationCount > 0 ? Double(painlessCount) / Double(validIrritationCount) : nil
    }
}

enum DayCalendarSeverity: Int, Hashable, Comparable {
    case painless = 0
    case mild = 1
    case stinging = 2

    static func < (lhs: DayCalendarSeverity, rhs: DayCalendarSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

struct DayCalendarStatus: Hashable {
    var date: String
    var entryIDs: [String]
    var worstSeverity: DayCalendarSeverity

    var count: Int { entryIDs.count }
}

enum ShaveIntervalBucket: CaseIterable, Hashable {
    case daily, oneDayGap, twoDayGap, threeDayGap, fourPlusDays

    init?(calendarDays: Int) {
        switch calendarDays {
        case 1: self = .daily
        case 2: self = .oneDayGap
        case 3: self = .twoDayGap
        case 4: self = .threeDayGap
        case 5...: self = .fourPlusDays
        default: return nil
        }
    }

    func label(isEnglish: Bool) -> String {
        switch self {
        case .daily: return isEnglish ? "Daily" : "日刮"
        case .oneDayGap: return isEnglish ? "1-Day Gap" : "隔日"
        case .twoDayGap: return isEnglish ? "2-Day Gap" : "隔两日"
        case .threeDayGap: return isEnglish ? "3-Day Gap" : "隔三日"
        case .fourPlusDays: return isEnglish ? "4+ Days" : "隔数日"
        }
    }
}

/// 统计与解析衍生快照（与 JournalStore.revision 绑定，单次扫描 entries 构建，彻底避免视图渲染重复全量重算）
struct StatisticsSnapshot {
    var revision: UInt64
    var isEnglish: Bool
    var totalEntries: Int
    var validResultCount: Int
    var validIrritationCount: Int
    var bbsCount: Int
    var painlessCount: Int
    var hotTowelCount: Int
    var afterShowerCount: Int
    var alumCount: Int
    var avgIntervalDays: Double
    var latheringDistribution: [DistributionSlice]
    var loadingDistribution: [DistributionSlice]
    var resultDistribution: [DistributionSlice]
    var irritationDistribution: [DistributionSlice]
    var irritationCountsByLevel: [IrritationLevel: Int]
    var weekdayDistribution: [DistributionSlice]
    var intervalByEntryID: [String: ShaveIntervalBucket] = [:]
    var intervalBucketDistribution: [DistributionSlice]
    var passStructureDistribution: [DistributionSlice]
    var habitComfortStats: [HabitComfortStat]
    var razorComfortStats: [GearComfortStat]
    var bladeComfortStats: [GearComfortStat]
    var monthlyTrend: [MonthlyShavePoint]
    var comboStats: [RazorBladeComboStat]
    var bladeLongevityStats: [BladeLongevityStat]
    var parsedProcessByEntryID: [String: ParsedProcess]
    var entriesByDate: [String: [JournalEntry]]
    var calendarStatusByDate: [String: DayCalendarStatus]

    var bbsRate: Double {
        validResultCount > 0 ? Double(bbsCount) / Double(validResultCount) : 0
    }

    var painlessRate: Double {
        validIrritationCount > 0 ? Double(painlessCount) / Double(validIrritationCount) : 0
    }

    var hotTowelRate: Double {
        totalEntries > 0 ? Double(hotTowelCount) / Double(totalEntries) : 0
    }

    var afterShowerRate: Double {
        totalEntries > 0 ? Double(afterShowerCount) / Double(totalEntries) : 0
    }

    var alumRate: Double {
        totalEntries > 0 ? Double(alumCount) / Double(totalEntries) : 0
    }

    static let empty = StatisticsSnapshot(
        revision: 0,
        isEnglish: false,
        totalEntries: 0,
        validResultCount: 0,
        validIrritationCount: 0,
        bbsCount: 0,
        painlessCount: 0,
        hotTowelCount: 0,
        afterShowerCount: 0,
        alumCount: 0,
        avgIntervalDays: 0,
        latheringDistribution: [],
        loadingDistribution: [],
        resultDistribution: [],
        irritationDistribution: [],
        irritationCountsByLevel: [:],
        weekdayDistribution: [],
        intervalBucketDistribution: [],
        passStructureDistribution: [],
        habitComfortStats: [],
        razorComfortStats: [],
        bladeComfortStats: [],
        monthlyTrend: [],
        comboStats: [],
        bladeLongevityStats: [],
        parsedProcessByEntryID: [:],
        entriesByDate: [:],
        calendarStatusByDate: [:]
    )
}
