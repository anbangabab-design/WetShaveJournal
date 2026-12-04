import Foundation

/// 预编译正则的过程文本解析器（R04）：消除高频调用时的 NSRegularExpression 重复编译开销
enum ProcessParser {
    private static let globalSettingRegex = try! NSRegularExpression(pattern: #"^(\d+(?:\.\d+)?)\s*档"#)

    private struct PassMatcher {
        let type: ShavePassType
        let char: String
        let beforeRegex: NSRegularExpression
        let afterRegex: NSRegularExpression
    }

    private static let passMatchers: [PassMatcher] = [
        (.wtg, "顺"), (.xtg, "横"), (.atg, "逆"), (.pickup, "补")
    ].map { type, ch in
        PassMatcher(
            type: type,
            char: ch,
            beforeRegex: try! NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*档?\s*"# + ch),
            afterRegex: try! NSRegularExpression(pattern: ch + #"\s*(\d+(?:\.\d+)?)"#)
        )
    }

    private static let stripRegexes: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?i)\b(?:BBS|DFS|CCS|SAS)\b"#),
        try! NSRegularExpression(pattern: #"(?i)(?:BBS|DFS|CCS|SAS)"#),
        try! NSRegularExpression(pattern: #"微微痛|无痛|微痛|刺痛"#),
        try! NSRegularExpression(pattern: #"[一二三四五六七八九十\d]+(?:\.\d+)?\s*档?"#),
        try! NSRegularExpression(pattern: #"顺刮|横刮|逆刮|补刀|[顺横逆补]"#)
    ]
    private static let whitespaceCollapseRegex = try! NSRegularExpression(pattern: #"\s+"#)
    private static let noteTrimChars = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。.;；/+-·"))

    private static let cnNumPairs: [(String, String)] = [
        ("一", "1"), ("二", "2"), ("三", "3"), ("四", "4"), ("五", "5"),
        ("六", "6"), ("七", "7"), ("八", "8"), ("九", "9"), ("十", "10")
    ]

    static func parse(_ text: String) -> ParsedProcess {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedProcess(passes: [], result: nil, irritation: nil, note: "")
        }

        var normalizedForPass = trimmed
        for (cn, num) in cnNumPairs where normalizedForPass.contains(cn) {
            normalizedForPass = normalizedForPass.replacingOccurrences(of: cn, with: num)
        }

        var result: ShaveResult? = nil
        let upper = trimmed.uppercased()
        if upper.contains("BBS") { result = .bbs }
        else if upper.contains("DFS") { result = .dfs }
        else if upper.contains("CCS") { result = .ccs }
        else if upper.contains("SAS") { result = .sas }

        var irritation: IrritationLevel? = nil
        if trimmed.contains("刺痛") { irritation = .stinging }
        else if trimmed.contains("微痛") { irritation = .mild }
        else if trimmed.contains("无痛") { irritation = .painless }

        let normRange = NSRange(normalizedForPass.startIndex..., in: normalizedForPass)
        var globalSetting = ""
        if let m = globalSettingRegex.firstMatch(in: normalizedForPass, range: normRange),
           let r = Range(m.range(at: 1), in: normalizedForPass) {
            globalSetting = String(normalizedForPass[r])
        }

        var passes: [PassStep] = []
        passes.reserveCapacity(4)
        for matcher in passMatchers where normalizedForPass.contains(matcher.char) {
            var setting = globalSetting
            if let m = matcher.beforeRegex.firstMatch(in: normalizedForPass, range: normRange),
               let r = Range(m.range(at: 1), in: normalizedForPass) {
                setting = String(normalizedForPass[r])
            } else if let m = matcher.afterRegex.firstMatch(in: normalizedForPass, range: normRange),
                      let r = Range(m.range(at: 1), in: normalizedForPass) {
                setting = String(normalizedForPass[r])
            }
            passes.append(PassStep(pass: matcher.type, setting: setting))
        }

        var leftover = trimmed
        for regex in stripRegexes {
            let range = NSRange(leftover.startIndex..., in: leftover)
            leftover = regex.stringByReplacingMatches(in: leftover, range: range, withTemplate: " ")
        }
        let trimmedLeftover = leftover.trimmingCharacters(in: noteTrimChars)
        let note: String
        if trimmedLeftover.isEmpty {
            note = ""
        } else {
            let r = NSRange(trimmedLeftover.startIndex..., in: trimmedLeftover)
            note = whitespaceCollapseRegex.stringByReplacingMatches(in: trimmedLeftover, range: r, withTemplate: " ")
        }

        return ParsedProcess(passes: passes, result: result, irritation: irritation, note: note)
    }
}

/// 纯函数单次遍历统计分析引擎（R04 / S09 / v1.4.7 严谨分母与归因口径）
enum StatisticsEngine {
    private struct MonthBucket {
        var count: Int = 0
        var validResultCount: Int = 0
        var bbsCount: Int = 0
        var validIrritationCount: Int = 0
        var painlessCount: Int = 0
    }

    private struct HabitBucket {
        var total: Int = 0
        var validIrritation: Int = 0
        var painless: Int = 0
    }

    private struct BladeTimelineState {
        var identity: GearIdentity
        var brand: String
        var name: String
        var totalShaves: Int = 0
        var maxUseCount: Int = 1
        var completedCycles: [Int] = []
        var openStarted: Bool = false
        var openAmbiguous: Bool = false
        var openMax: Int = 0
        var unclosedOrAmbiguousCount: Int = 0
        var validIrritationCount: Int = 0
        var painlessCount: Int = 0
    }

    static func buildSnapshot(
        database: JournalDatabase,
        revision: UInt64,
        isEnglish: Bool
    ) -> StatisticsSnapshot {
        let entries = database.entries
        guard !entries.isEmpty else {
            return StatisticsSnapshot(
                revision: revision,
                isEnglish: isEnglish,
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

        var parsedByTextCache: [String: ParsedProcess] = [:]
        parsedByTextCache.reserveCapacity(min(entries.count, 512))
        var parsedByEntryID: [String: ParsedProcess] = [:]
        parsedByEntryID.reserveCapacity(entries.count)

        var resolveRazorCache: [String: (identity: GearIdentity, override: GearOverride)] = [:]
        var resolveBladeCache: [String: (identity: GearIdentity, override: GearOverride)] = [:]

        func resolvedRazor(_ raw: String) -> (identity: GearIdentity, override: GearOverride) {
            if let hit = resolveRazorCache[raw] { return hit }
            let ov = GearCatalogService.resolveGear(category: .razor, rawValue: raw, in: database).override
            let id = GearIdentity(category: .razor, override: ov)
            let pair = (id, ov)
            resolveRazorCache[raw] = pair
            return pair
        }

        func resolvedBlade(_ raw: String) -> (identity: GearIdentity, override: GearOverride) {
            if let hit = resolveBladeCache[raw] { return hit }
            let ov = GearCatalogService.resolveGear(category: .blade, rawValue: raw, in: database).override
            let id = GearIdentity(category: .blade, override: ov)
            let pair = (id, ov)
            resolveBladeCache[raw] = pair
            return pair
        }

        // 先按时间正序排列副本以支持刀片轮次时间轴识别
        let chronologicalEntries = entries.sorted { a, b in
            if a.date != b.date { return a.date < b.date }
            return a.id < b.id
        }

        var validResultCount = 0
        var validIrritationCount = 0
        var bbsCount = 0
        var painlessCount = 0
        var hotTowelCount = 0
        var afterShowerCount = 0
        var alumCount = 0

        var uniqueCalendarDays: Set<Date> = []
        var weekdayCounts = [Int](repeating: 0, count: 7) // 0=Mon .. 6=Sun
        var passStructureCounts: [String: Int] = [:]

        var latheringCounts: [String: Int] = [:]
        var loadingCounts: [String: Int] = [:]
        var resultCounts: [ShaveResult: Int] = [:]
        var irritationCounts: [IrritationLevel: Int] = [:]
        var monthBuckets: [String: MonthBucket] = [:]

        // 习惯分组舒适度对照（包含显式「未知/未记录」桶）
        var habitBuckets: [String: [String: HabitBucket]] = [:]
        func recordHabit(group: String, bucket: String, irritation: IrritationLevel?) {
            var hb = habitBuckets[group, default: [:]][bucket] ?? HabitBucket()
            hb.total += 1
            if let irr = irritation {
                hb.validIrritation += 1
                if irr == .painless { hb.painless += 1 }
            }
            habitBuckets[group, default: [:]][bucket] = hb
        }

        var comboMap: [String: RazorBladeComboStat] = [:]
        var razorComfortMap: [GearIdentity: GearComfortStat] = [:]
        var bladeComfortMap: [GearIdentity: GearComfortStat] = [:]
        var bladeTimelineMap: [GearIdentity: BladeTimelineState] = [:]

        var entriesByDate: [String: [JournalEntry]] = [:]
        var calendarSeverityByDate: [String: DayCalendarSeverity] = [:]

        let cal = Calendar.current

        for entry in chronologicalEntries {
            let procText = entry.processText
            let proc: ParsedProcess
            if let hit = parsedByTextCache[procText] {
                proc = hit
            } else {
                proc = ProcessParser.parse(procText)
                parsedByTextCache[procText] = proc
            }
            parsedByEntryID[entry.id] = proc

            if let res = proc.result {
                validResultCount += 1
                resultCounts[res, default: 0] += 1
                if res == .bbs { bbsCount += 1 }
            }
            if let irr = proc.irritation {
                validIrritationCount += 1
                irritationCounts[irr, default: 0] += 1
                if irr == .painless { painlessCount += 1 }
            }

            if !proc.passes.isEmpty {
                let hasPickup = proc.passes.contains { $0.pass == .pickup }
                let nonPickup = proc.passes.filter { $0.pass != .pickup }.count
                let key: String
                if hasPickup {
                    key = isEnglish ? "With Pickup" : "含补刀"
                } else {
                    switch nonPickup {
                    case 1: key = isEnglish ? "1 Pass" : "1 道"
                    case 2: key = isEnglish ? "2 Passes" : "2 道"
                    default: key = isEnglish ? "3+ Passes" : "3 道+"
                    }
                }
                passStructureCounts[key, default: 0] += 1
            }

            // 习惯显式三态归类：是 / 否 / 未知
            let explicitHot = entry.fieldValue(for: "是否热敷")
            let hotBucket: String
            if explicitHot.hasPrefix("是") || entry.afterShower.contains("热敷") || entry.preShave.contains("热敷") || procText.contains("热敷") {
                hotTowelCount += 1
                hotBucket = "yes"
            } else if explicitHot.hasPrefix("否") {
                hotBucket = "no"
            } else {
                hotBucket = "unknown"
            }
            recordHabit(group: "hotTowel", bucket: hotBucket, irritation: proc.irritation)

            let showerBucket: String
            if entry.afterShower.hasPrefix("是") {
                afterShowerCount += 1
                showerBucket = "yes"
            } else if entry.afterShower.hasPrefix("否") {
                showerBucket = "no"
            } else {
                showerBucket = "unknown"
            }
            recordHabit(group: "afterShower", bucket: showerBucket, irritation: proc.irritation)

            let alumBucket: String
            if entry.alum.hasPrefix("是") {
                alumCount += 1
                alumBucket = "yes"
            } else if entry.alum.hasPrefix("否") {
                alumBucket = "no"
            } else {
                alumBucket = "unknown"
            }
            recordHabit(group: "alum", bucket: alumBucket, irritation: proc.irritation)

            let lath = entry.pureLatheringMethod
            let lathBucket: String
            if !lath.isEmpty {
                latheringCounts[lath, default: 0] += 1
                if lath == "碗起" { lathBucket = "bowl" }
                else if lath == "脸起" { lathBucket = "face" }
                else { lathBucket = "other" }
            } else {
                lathBucket = "unknown"
            }
            recordHabit(group: "lather", bucket: lathBucket, irritation: proc.irritation)

            let load = entry.loadingMethod
            if !load.isEmpty { loadingCounts[load, default: 0] += 1 }

            if let d = entry.parsedDate {
                uniqueCalendarDays.insert(cal.startOfDay(for: d))
                let wd = cal.component(.weekday, from: d) // 1=Sun, 2=Mon..7=Sat
                let monIndex = (wd + 5) % 7
                weekdayCounts[monIndex] += 1
            }

            if entry.date.count >= 7 {
                let ym = String(entry.date.prefix(7))
                var mb = monthBuckets[ym] ?? MonthBucket()
                mb.count += 1
                if let res = proc.result {
                    mb.validResultCount += 1
                    if res == .bbs { mb.bbsCount += 1 }
                }
                if let irr = proc.irritation {
                    mb.validIrritationCount += 1
                    if irr == .painless { mb.painlessCount += 1 }
                }
                monthBuckets[ym] = mb
            }

            // 日历按日期分组与最严重肤感状态聚合（供日记页日历弹窗使用，完整保留）
            entriesByDate[entry.date, default: []].append(entry)
            let sev = calendarSeverity(for: proc, rawProcess: procText)
            if let prev = calendarSeverityByDate[entry.date] {
                if sev > prev { calendarSeverityByDate[entry.date] = sev }
            } else {
                calendarSeverityByDate[entry.date] = sev
            }

            // S09：优先按编号槽位精确配对；以规范 GearIdentity 作键避免同名不同底板混淆
            let slottedRazors = entry.slottedFieldValues(prefix: "剃须刀")
            let slottedBlades = entry.slottedFieldValues(prefix: "刀片")
            let resolvedRazors = slottedRazors.map { (slot: $0.slot, raw: $0.value, resolved: resolvedRazor($0.value)) }
            let resolvedBlades = slottedBlades.map { (slot: $0.slot, raw: $0.value, resolved: resolvedBlade($0.value)) }

            let pairs = pairRazorsAndBlades(razors: slottedRazors, blades: slottedBlades)
            let isSingleComboAttributable = (pairs.count == 1 && resolvedRazors.count == 1 && resolvedBlades.count == 1)

            for (rawRazor, rawBlade) in pairs {
                let (rId, rOv) = resolvedRazor(rawRazor)
                let (bId, bOv) = resolvedBlade(rawBlade)
                let key = "\(rId.key)||\(bId.key)"
                let specParts = [rOv.plateType?.displayName, rOv.gapOrSpec].compactMap { s -> String? in
                    guard let s, !s.isEmpty else { return nil }
                    return s
                }
                var stat = comboMap[key] ?? RazorBladeComboStat(
                    razorIdentity: rId,
                    bladeIdentity: bId,
                    razorBrand: rOv.brand,
                    razorName: rOv.name,
                    razorSpecSuffix: specParts.joined(separator: " "),
                    bladeBrand: bOv.brand,
                    bladeName: bOv.name,
                    uses: 0,
                    validResultCount: 0,
                    bbsCount: 0,
                    validIrritationCount: 0,
                    painlessCount: 0,
                    mildCount: 0,
                    stingingCount: 0
                )
                stat.uses += 1
                // 仅单组合可明确归因时计入舒适度/净度样本分母，避免双刀同篇污染评价
                if isSingleComboAttributable {
                    if let res = proc.result {
                        stat.validResultCount += 1
                        if res == .bbs { stat.bbsCount += 1 }
                    }
                    if let irr = proc.irritation {
                        stat.validIrritationCount += 1
                        switch irr {
                        case .painless: stat.painlessCount += 1
                        case .mild: stat.mildCount += 1
                        case .stinging: stat.stingingCount += 1
                        }
                    }
                }
                comboMap[key] = stat
            }

            // 单品舒适度归因：仅纳入单剃须刀 / 单刀片可明确归因的日记
            if resolvedRazors.count == 1 {
                let (rId, rOv) = resolvedRazors[0].resolved
                var rc = razorComfortMap[rId] ?? GearComfortStat(
                    identity: rId,
                    brand: rOv.brand,
                    displayName: rOv.canonicalDisplayName,
                    attributableShaves: 0,
                    validIrritationCount: 0,
                    painlessCount: 0,
                    validResultCount: 0,
                    bbsCount: 0
                )
                rc.attributableShaves += 1
                if let irr = proc.irritation {
                    rc.validIrritationCount += 1
                    if irr == .painless { rc.painlessCount += 1 }
                }
                if let res = proc.result {
                    rc.validResultCount += 1
                    if res == .bbs { rc.bbsCount += 1 }
                }
                razorComfortMap[rId] = rc
            }

            if resolvedBlades.count == 1 {
                let (bId, bOv) = resolvedBlades[0].resolved
                var bc = bladeComfortMap[bId] ?? GearComfortStat(
                    identity: bId,
                    brand: bOv.brand,
                    displayName: bOv.name,
                    attributableShaves: 0,
                    validIrritationCount: 0,
                    painlessCount: 0,
                    validResultCount: 0,
                    bbsCount: 0
                )
                bc.attributableShaves += 1
                if let irr = proc.irritation {
                    bc.validIrritationCount += 1
                    if irr == .painless { bc.painlessCount += 1 }
                }
                if let res = proc.result {
                    bc.validResultCount += 1
                    if res == .bbs { bc.bbsCount += 1 }
                }
                bladeComfortMap[bId] = bc
            }

            // 刀片寿命轮次状态机（区分完整 1st→结束 轮次、进行中轮次、以及缺起点/并行未归类记录）
            let bladeCountsInEntry = Dictionary(grouping: resolvedBlades, by: { $0.resolved.identity }).mapValues(\.count)
            let singleBladeAttributable = (resolvedBlades.count == 1)
            for item in resolvedBlades {
                let parsed = GearKnowledgeBase.parseBladeUsage(item.raw)
                let (bId, bOv) = item.resolved
                var st = bladeTimelineMap[bId] ?? BladeTimelineState(identity: bId, brand: bOv.brand, name: bOv.name)
                st.totalShaves += 1
                if let u = parsed.useCount {
                    st.maxUseCount = max(st.maxUseCount, u)
                }
                if singleBladeAttributable, let irr = proc.irritation {
                    st.validIrritationCount += 1
                    if irr == .painless { st.painlessCount += 1 }
                }

                let isDuplicateSameBladeInEntry = (bladeCountsInEntry[bId] ?? 0) > 1
                if isDuplicateSameBladeInEntry {
                    // 同篇并行使用同款刀片，无法区分物理刀片轮次归属
                    if st.openStarted && !st.openAmbiguous {
                        st.openAmbiguous = true
                    }
                    st.unclosedOrAmbiguousCount += 1
                } else if let u = parsed.useCount {
                    if u == 1 {
                        if st.openStarted && !st.openAmbiguous && st.openMax > 0 {
                            st.completedCycles.append(st.openMax)
                        }
                        st.openStarted = true
                        st.openAmbiguous = false
                        st.openMax = 1
                    } else if u > 1 {
                        if st.openStarted && !st.openAmbiguous {
                            if u > st.openMax {
                                st.openMax = u
                            } else {
                                // 出现非递增序号（如 3rd 后出现 2nd），说明存在并行混用
                                st.openAmbiguous = true
                                st.unclosedOrAmbiguousCount += 1
                            }
                        } else {
                            // 缺少 1st 起点或当前轮次已标记并行模糊
                            st.unclosedOrAmbiguousCount += 1
                        }
                    }
                }
                bladeTimelineMap[bId] = st
            }
        }

        // 构建连续月度序列（首尾之间无记录月份补 0，且比率保持 nil 供折线断开显示）
        let monthlyTrend = buildContinuousMonthlyTrend(from: monthBuckets)

        // 去重日历日计算平均间隔与分桶分布
        let sortedUniqueDays = uniqueCalendarDays.sorted()
        var intervalBuckets = [0, 0, 0, 0] // 1d, 2d, 3d, 4d+
        var totalGapDays = 0
        if sortedUniqueDays.count >= 2 {
            for idx in 1..<sortedUniqueDays.count {
                let diff = cal.dateComponents([.day], from: sortedUniqueDays[idx - 1], to: sortedUniqueDays[idx]).day ?? 0
                guard diff > 0 else { continue }
                totalGapDays += diff
                switch diff {
                case 1: intervalBuckets[0] += 1
                case 2: intervalBuckets[1] += 1
                case 3: intervalBuckets[2] += 1
                default: intervalBuckets[3] += 1
                }
            }
        }
        let avgIntervalDays: Double = sortedUniqueDays.count >= 2
            ? Double(totalGapDays) / Double(sortedUniqueDays.count - 1)
            : 0

        let intervalLabels = isEnglish
            ? ["1d", "2d", "3d", "4d+"]
            : ["1 天", "2 天", "3 天", "4 天+"]
        let intervalBucketDistribution = zip(intervalLabels, intervalBuckets).map {
            DistributionSlice(name: $0.0, count: $0.1)
        }

        let weekdayLabels = isEnglish
            ? ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            : ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        let weekdayDistribution = zip(weekdayLabels, weekdayCounts).map {
            DistributionSlice(name: $0.0, count: $0.1)
        }

        let passOrder = isEnglish
            ? ["1 Pass", "2 Passes", "3+ Passes", "With Pickup"]
            : ["1 道", "2 道", "3 道+", "含补刀"]
        let passStructureDistribution = passOrder.compactMap { label -> DistributionSlice? in
            guard let c = passStructureCounts[label], c > 0 else { return nil }
            return DistributionSlice(name: label, count: c)
        }

        let habitComfortStats = buildHabitComfortStats(from: habitBuckets, isEnglish: isEnglish)

        let latheringDist = latheringCounts
            .map { DistributionSlice(name: L10n.latheringDisplay($0.key), count: $0.value) }
            .sorted { $0.count > $1.count }

        let loadingDist = loadingCounts
            .map { DistributionSlice(name: L10n.loadingDisplay($0.key), count: $0.value) }
            .sorted { $0.count > $1.count }

        let resultDist = ShaveResult.allCases.compactMap { r -> DistributionSlice? in
            guard let c = resultCounts[r], c > 0 else { return nil }
            return DistributionSlice(name: r.displayName, count: c)
        }

        let irritationDist = IrritationLevel.allCases.compactMap { irr -> DistributionSlice? in
            guard let c = irritationCounts[irr], c > 0 else { return nil }
            return DistributionSlice(name: irr.displayName, count: c)
        }

        let comboStats = Array(comboMap.values).sorted { a, b in
            if a.uses != b.uses { return a.uses > b.uses }
            return a.comfortScore > b.comfortScore
        }

        let bladeLongevityStats: [BladeLongevityStat] = bladeTimelineMap.values.compactMap { st in
            guard st.totalShaves >= 2 else { return nil }
            let completedAvg: Double? = st.completedCycles.isEmpty
                ? nil
                : Double(st.completedCycles.reduce(0, +)) / Double(st.completedCycles.count)
            let inProgress: Int? = (st.openStarted && !st.openAmbiguous && st.openMax > 0) ? st.openMax : nil
            let fallbackAvg = completedAvg ?? Double(inProgress ?? st.maxUseCount)
            return BladeLongevityStat(
                identity: st.identity,
                brand: st.brand,
                bladeName: st.name,
                totalShaves: st.totalShaves,
                maxUseCount: st.maxUseCount,
                avgCompletedCycleUses: completedAvg,
                completedCycleCount: st.completedCycles.count,
                inProgressUseCount: inProgress,
                unclosedOrAmbiguousCount: st.unclosedOrAmbiguousCount,
                avgCycleUses: fallbackAvg,
                validIrritationCount: st.validIrritationCount,
                painlessCount: st.painlessCount,
                isEstimated: true
            )
        }
        .sorted { $0.totalShaves > $1.totalShaves }

        let razorComfortStats = Array(razorComfortMap.values).sorted { $0.attributableShaves > $1.attributableShaves }
        let bladeComfortStats = Array(bladeComfortMap.values).sorted { $0.attributableShaves > $1.attributableShaves }

        // entriesByDate 保持与原 database.entries 倒序展示一致
        var groupedEntriesByDate: [String: [JournalEntry]] = [:]
        for entry in entries {
            groupedEntriesByDate[entry.date, default: []].append(entry)
        }

        var calendarStatusByDate: [String: DayCalendarStatus] = [:]
        calendarStatusByDate.reserveCapacity(groupedEntriesByDate.count)
        for (date, list) in groupedEntriesByDate {
            calendarStatusByDate[date] = DayCalendarStatus(
                date: date,
                entryIDs: list.map(\.id),
                worstSeverity: calendarSeverityByDate[date] ?? .painless
            )
        }

        return StatisticsSnapshot(
            revision: revision,
            isEnglish: isEnglish,
            totalEntries: entries.count,
            validResultCount: validResultCount,
            validIrritationCount: validIrritationCount,
            bbsCount: bbsCount,
            painlessCount: painlessCount,
            hotTowelCount: hotTowelCount,
            afterShowerCount: afterShowerCount,
            alumCount: alumCount,
            avgIntervalDays: avgIntervalDays,
            latheringDistribution: latheringDist,
            loadingDistribution: loadingDist,
            resultDistribution: resultDist,
            irritationDistribution: irritationDist,
            irritationCountsByLevel: irritationCounts,
            weekdayDistribution: weekdayDistribution,
            intervalBucketDistribution: intervalBucketDistribution,
            passStructureDistribution: passStructureDistribution,
            habitComfortStats: habitComfortStats,
            razorComfortStats: razorComfortStats,
            bladeComfortStats: bladeComfortStats,
            monthlyTrend: monthlyTrend,
            comboStats: comboStats,
            bladeLongevityStats: bladeLongevityStats,
            parsedProcessByEntryID: parsedByEntryID,
            entriesByDate: groupedEntriesByDate,
            calendarStatusByDate: calendarStatusByDate
        )
    }

    private static func buildContinuousMonthlyTrend(from buckets: [String: MonthBucket]) -> [MonthlyShavePoint] {
        let validKeys = buckets.keys.filter { parseYearMonth($0) != nil }.sorted()
        guard let firstKey = validKeys.first,
              let lastKey = validKeys.last,
              let startYM = parseYearMonth(firstKey),
              let endYM = parseYearMonth(lastKey) else {
            return buckets.sorted { $0.key < $1.key }.map { ym, b in
                MonthlyShavePoint(
                    month: ym,
                    count: b.count,
                    validResultCount: b.validResultCount,
                    bbsCount: b.bbsCount,
                    validIrritationCount: b.validIrritationCount,
                    painlessCount: b.painlessCount
                )
            }
        }

        var result: [MonthlyShavePoint] = []
        var year = startYM.year
        var month = startYM.month
        var guardSteps = 0
        while (year < endYM.year || (year == endYM.year && month <= endYM.month)) && guardSteps < 360 {
            let ym = String(format: "%04d-%02d", year, month)
            let b = buckets[ym] ?? MonthBucket()
            result.append(MonthlyShavePoint(
                month: ym,
                count: b.count,
                validResultCount: b.validResultCount,
                bbsCount: b.bbsCount,
                validIrritationCount: b.validIrritationCount,
                painlessCount: b.painlessCount
            ))
            month += 1
            if month > 12 {
                month = 1
                year += 1
            }
            guardSteps += 1
        }
        return result
    }

    private static func parseYearMonth(_ ym: String) -> (year: Int, month: Int)? {
        let parts = ym.split(separator: "-")
        guard parts.count == 2,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              (1990...2100).contains(y),
              (1...12).contains(m) else {
            return nil
        }
        return (y, m)
    }

    private static func buildHabitComfortStats(
        from map: [String: [String: HabitBucket]],
        isEnglish: Bool
    ) -> [HabitComfortStat] {
        let specs: [(group: String, bucket: String, zh: String, en: String)] = [
            ("hotTowel", "yes", "热敷·是", "Hot Towel: Yes"),
            ("hotTowel", "no", "热敷·否", "Hot Towel: No"),
            ("hotTowel", "unknown", "热敷·未知", "Hot Towel: Unknown"),
            ("afterShower", "yes", "浴后·是", "Shower: Yes"),
            ("afterShower", "no", "浴后·否", "Shower: No"),
            ("afterShower", "unknown", "浴后·未知", "Shower: Unknown"),
            ("lather", "bowl", "碗起", "Bowl Lather"),
            ("lather", "face", "脸起", "Face Lather"),
            ("lather", "unknown", "起泡·未知", "Lather: Unknown"),
            ("alum", "yes", "明矾·是", "Alum: Yes"),
            ("alum", "no", "明矾·否", "Alum: No"),
            ("alum", "unknown", "明矾·未知", "Alum: Unknown")
        ]
        return specs.compactMap { spec in
            guard let hb = map[spec.group]?[spec.bucket], hb.total > 0 else { return nil }
            return HabitComfortStat(
                groupID: spec.group,
                bucket: spec.bucket,
                label: isEnglish ? spec.en : spec.zh,
                totalCount: hb.total,
                validIrritationCount: hb.validIrritation,
                painlessCount: hb.painless
            )
        }
    }

    static func pairRazorsAndBlades(
        razors: [(slot: String, value: String)],
        blades: [(slot: String, value: String)]
    ) -> [(razor: String, blade: String)] {
        guard !razors.isEmpty, !blades.isEmpty else { return [] }

        let bladeBySlot: [String: String] = Dictionary(
            blades.map { ($0.slot, $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        let hasNumberedSlots = razors.contains { !$0.slot.isEmpty } && blades.contains { !$0.slot.isEmpty }
        if hasNumberedSlots {
            let matched = razors.compactMap { r -> (String, String)? in
                guard let b = bladeBySlot[r.slot] else { return nil }
                return (r.value, b)
            }
            if !matched.isEmpty {
                return matched
            }
        }

        let pairCount = min(razors.count, blades.count)
        return (0..<pairCount).map { (razors[$0].value, blades[$0].value) }
    }

    private static func calendarSeverity(for parsed: ParsedProcess, rawProcess: String) -> DayCalendarSeverity {
        if parsed.irritation == .stinging || rawProcess.contains("刮伤") || rawProcess.contains("出血") || rawProcess.contains("血点") {
            return .stinging
        }
        if parsed.irritation == .mild {
            return .mild
        }
        return .painless
    }

    /// 复用已构建的 StatisticsSnapshot 与 GearCatalogSnapshot 生成 AI 复盘摘要（消除重复全量解析）
    static func buildDiagnosisStatsSummary(
        database: JournalDatabase,
        catalog: GearCatalogSnapshot,
        snapshot: StatisticsSnapshot
    ) -> String {
        let entries = database.entries
        let parsedList = entries.compactMap { snapshot.parsedProcessByEntryID[$0.id] }
        let bbsValid = parsedList.filter { $0.result != nil }
        let bbsPct = bbsValid.isEmpty ? 0 : Int(Double(bbsValid.filter { $0.result == .bbs }.count) / Double(bbsValid.count) * 100)
        let irrValid = parsedList.filter { $0.irritation != nil }
        let painlessPct = irrValid.isEmpty ? 0 : Int(Double(irrValid.filter { $0.irritation == .painless }.count) / Double(irrValid.count) * 100)
        let mildPct = irrValid.isEmpty ? 0 : Int(Double(irrValid.filter { $0.irritation == .mild }.count) / Double(irrValid.count) * 100)
        let stingPct = irrValid.isEmpty ? 0 : Int(Double(irrValid.filter { $0.irritation == .stinging }.count) / Double(irrValid.count) * 100)

        let habitLines = snapshot.habitComfortStats.map { stat in
            let rate = stat.painlessRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "n/a"
            return "\(stat.label): \(rate) painless (n=\(stat.validIrritationCount)/\(stat.totalCount))"
        }.joined(separator: "; ")

        let topRazors = catalog.items(for: .razor).prefix(6).map { "\($0.name)(\($0.count))" }.joined(separator: ", ")
        let topBlades = catalog.items(for: .blade).prefix(6).map { "\($0.name)(\($0.count))" }.joined(separator: ", ")
        let topBrushes = catalog.items(for: .brush).prefix(5).map { "\($0.name)(\($0.count))" }.joined(separator: ", ")
        let topSoaps = catalog.items(for: .soap).prefix(5).map { "\($0.name)(\($0.count))" }.joined(separator: ", ")

        let combos = snapshot.comboStats
        let golden = combos.filter { $0.validIrritationCount >= 2 }.sorted { $0.comfortScore > $1.comfortScore }.prefix(6)
            .map { "\($0.razorDisplayName) + \($0.bladeName) (\(Int($0.painlessRate * 100))% painless [n=\($0.validIrritationCount)], \(Int($0.bbsRate * 100))% BBS [n=\($0.validResultCount)], uses=\($0.uses))" }
            .joined(separator: "; ")
        let stinging = combos.filter { $0.stingingCount > 0 || ($0.mildCount > 0 && $0.painlessCount == 0 && $0.validIrritationCount > 0) }
            .sorted { $0.stingingCount > $1.stingingCount }.prefix(6)
            .map { "\($0.razorDisplayName) + \($0.bladeName) (stinging:\($0.stingingCount), mild:\($0.mildCount), n=\($0.validIrritationCount))" }
            .joined(separator: "; ")

        return """
        Total SOTD entries: \(entries.count)
        BBS rate: \(bbsPct)% (n=\(bbsValid.count))
        Comfort breakdown: Painless \(painlessPct)%, Mild \(mildPct)%, Stinging \(stingPct)% (n=\(irrValid.count))
        Habit comfort breakdown: \(habitLines)
        Top Razors: \(topRazors)
        Top Blades: \(topBlades)
        Top Brushes: \(topBrushes)
        Top Soaps: \(topSoaps)
        Golden Combos: \(golden.isEmpty ? "none" : golden)
        High-Irritation Combos: \(stinging.isEmpty ? "none" : stinging)
        """
    }
}
