import Foundation

// MARK: - 器材库多维排序

enum GearSortMode: String, CaseIterable, Identifiable {
    case usageCount
    case recentlyUsed
    case mostNeglected
    case nameAZ
    case specType

    var id: String { rawValue }

    var label: String {
        switch self {
        case .usageCount: return L10n.t("使用次数", "Most Used")
        case .recentlyUsed: return L10n.t("最近使用", "Recently Used")
        case .mostNeglected: return L10n.t("吃灰最久", "Most Neglected")
        case .nameAZ: return L10n.t("名称 A–Z", "Name A–Z")
        case .specType: return L10n.t("类型 / 规格", "Type / Spec")
        }
    }
}

struct GearTypeSection: Identifiable, Hashable {
    let id: String
    let title: String
    let items: [GearItem]
}

enum GearOrdering {
    static func isPlaceholderBrand(_ brand: String) -> Bool {
        let trimmed = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "品牌未注明" || trimmed == "无品牌"
    }

    static func specTypeKey(for item: GearItem) -> (rank: Int, label: String) {
        switch item.category {
        case .razor:
            if let rt = item.razorType, let idx = RazorType.allCases.firstIndex(of: rt) {
                return (idx, rt.displayName)
            }
            return (RazorType.allCases.count, L10n.t("未标注刀型", "Unspecified Type"))
        case .blade:
            if let bt = item.bladeType, let idx = BladeType.allCases.firstIndex(of: bt) {
                return (idx, bt.displayName)
            }
            return (BladeType.allCases.count, L10n.t("未标注类型", "Unspecified Type"))
        case .brush:
            if let bm = item.brushMaterial, let idx = BrushMaterial.allCases.firstIndex(of: bm) {
                return (idx, bm.displayName)
            }
            return (BrushMaterial.allCases.count, L10n.t("未标注毛材", "Unspecified Hair"))
        case .soap, .afterShave:
            return item.isSample
                ? (1, L10n.t("小样", "Samples"))
                : (0, L10n.t("正装", "Full Size"))
        case .preShave, .bowl:
            return (0, item.category.displayName)
        }
    }

    static func compareBrandNames(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsGeneric = isPlaceholderBrand(lhs)
        let rhsGeneric = isPlaceholderBrand(rhs)
        if lhsGeneric != rhsGeneric {
            return lhsGeneric ? .orderedDescending : .orderedAscending
        }
        let cmp = L10n.brandDisplay(lhs).localizedStandardCompare(L10n.brandDisplay(rhs))
        if cmp != .orderedSame { return cmp }
        return lhs.localizedStandardCompare(rhs)
    }

    static func compareItemNames(_ lhs: GearItem, _ rhs: GearItem) -> ComparisonResult {
        let brandCmp = compareBrandNames(lhs.brand, rhs.brand)
        if brandCmp != .orderedSame { return brandCmp }

        let lhsModel = lhs.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let rhsModel = rhs.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelCmp = (lhsModel.isEmpty ? lhs.name : lhsModel)
            .localizedStandardCompare(rhsModel.isEmpty ? rhs.name : rhsModel)
        if modelCmp != .orderedSame { return modelCmp }

        let nameCmp = lhs.name.localizedStandardCompare(rhs.name)
        if nameCmp != .orderedSame { return nameCmp }

        if lhs.id == rhs.id { return .orderedSame }
        return lhs.id < rhs.id ? .orderedAscending : .orderedDescending
    }

    static func areItemsInOrder(
        _ lhs: GearItem,
        _ rhs: GearItem,
        by mode: GearSortMode,
        prioritizeActive: Bool = true
    ) -> Bool {
        if prioritizeActive, lhs.status.searchPriority != rhs.status.searchPriority {
            return lhs.status.searchPriority < rhs.status.searchPriority
        }

        let lhsDate = lhs.lastUsedDate.trimmingCharacters(in: .whitespacesAndNewlines)
        let rhsDate = rhs.lastUsedDate.trimmingCharacters(in: .whitespacesAndNewlines)
        let lhsHasDate = !lhsDate.isEmpty
        let rhsHasDate = !rhsDate.isEmpty

        switch mode {
        case .usageCount:
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhsHasDate != rhsHasDate { return lhsHasDate }
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return compareItemNames(lhs, rhs) == .orderedAscending

        case .recentlyUsed:
            if lhsHasDate != rhsHasDate { return lhsHasDate }
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return compareItemNames(lhs, rhs) == .orderedAscending

        case .mostNeglected:
            if lhsHasDate != rhsHasDate { return lhsHasDate }
            if lhsDate != rhsDate { return lhsDate < rhsDate }
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            return compareItemNames(lhs, rhs) == .orderedAscending

        case .nameAZ:
            return compareItemNames(lhs, rhs) == .orderedAscending

        case .specType:
            let lhsSpec = specTypeKey(for: lhs)
            let rhsSpec = specTypeKey(for: rhs)
            if lhsSpec.rank != rhsSpec.rank { return lhsSpec.rank < rhsSpec.rank }
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if lhsHasDate != rhsHasDate { return lhsHasDate }
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return compareItemNames(lhs, rhs) == .orderedAscending
        }
    }

    static func sortItems(
        _ items: [GearItem],
        by mode: GearSortMode,
        prioritizeActive: Bool = true
    ) -> [GearItem] {
        items.sorted { areItemsInOrder($0, $1, by: mode, prioritizeActive: prioritizeActive) }
    }

    /// 供器材库单品视图在「类型 / 规格」排序下按类型分区展示；扁平化后与 `sortItems` 严格一致
    static func typeSections(
        for items: [GearItem],
        category: GearCategory,
        prioritizeActive: Bool = true
    ) -> [GearTypeSection]? {
        guard !items.isEmpty else { return nil }
        switch category {
        case .preShave, .bowl:
            return nil
        case .soap, .afterShave:
            let hasSample = items.contains(where: \.isSample)
            let hasFull = items.contains(where: { !$0.isSample })
            guard hasSample && hasFull else { return nil }
        case .razor, .blade, .brush:
            break
        }

        let sorted = sortItems(items, by: .specType, prioritizeActive: prioritizeActive)

        func groupBySpec(_ bucket: [GearItem], idPrefix: String) -> [GearTypeSection] {
            var order: [(id: String, title: String, items: [GearItem])] = []
            var idxByKey: [String: Int] = [:]
            for item in bucket {
                let key = specTypeKey(for: item)
                let secID = "\(idPrefix)|\(key.rank)|\(key.label)"
                if let idx = idxByKey[secID] {
                    order[idx].items.append(item)
                } else {
                    idxByKey[secID] = order.count
                    order.append((secID, key.label, [item]))
                }
            }
            return order.map { GearTypeSection(id: $0.id, title: $0.title, items: $0.items) }
        }

        guard prioritizeActive else {
            return groupBySpec(sorted, idPrefix: "all")
        }

        var sections: [GearTypeSection] = []
        let activeBucket = sorted.filter { $0.status.searchPriority == 0 }
        let borrowedBucket = sorted.filter { $0.status.searchPriority == 1 }
        let retiredBucket = sorted.filter { $0.status == .sold || $0.status == .outOfStock }
        let wishlist = sorted.filter { $0.status == .wishlist }

        sections.append(contentsOf: groupBySpec(activeBucket, idPrefix: "active"))
        if !borrowedBucket.isEmpty {
            sections.append(GearTypeSection(
                id: "status|borrowed",
                title: L10n.t("借用", "Borrowed"),
                items: borrowedBucket
            ))
        }
        if !retiredBucket.isEmpty {
            let retiredTitle = category == .blade
                ? L10n.t("无库存", "Out of Stock")
                : L10n.t("已出", "Sold")
            sections.append(GearTypeSection(
                id: "status|retired",
                title: retiredTitle,
                items: retiredBucket
            ))
        }
        if !wishlist.isEmpty {
            sections.append(GearTypeSection(id: "status|wishlist", title: GearStatus.wishlist.displayName, items: wishlist))
        }
        return sections
    }

    static func brandGroups(
        for items: [GearItem],
        by mode: GearSortMode,
        prioritizeActive: Bool = true
    ) -> [BrandGroup] {
        let grouped = Dictionary(grouping: items, by: \.brand)

        struct GroupMeta {
            let group: BrandGroup
            let bestStatusPriority: Int
            let earliestEligibleDate: String
            let primarySpecRank: Int
        }

        let metas: [GroupMeta] = grouped.map { brand, list in
            let sortedList = sortItems(list, by: mode, prioritizeActive: prioritizeActive)
            let bestPriority = sortedList.map(\.status.searchPriority).min() ?? 2
            let eligibleForGroupMetric: [GearItem] = prioritizeActive
                ? sortedList.filter { $0.status.searchPriority == bestPriority }
                : sortedList
            let datedEligible = eligibleForGroupMetric
                .map { $0.lastUsedDate.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let earliestDate = datedEligible.min() ?? ""
            let latestDate = eligibleForGroupMetric
                .map { $0.lastUsedDate.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .max() ?? (sortedList.map(\.lastUsedDate).max() ?? "")
            let primarySpecRank = eligibleForGroupMetric
                .map { specTypeKey(for: $0).rank }
                .min() ?? Int.max

            let group = BrandGroup(
                brand: brand,
                items: sortedList,
                totalUses: sortedList.reduce(0) { $0 + $1.count },
                latestDate: latestDate
            )
            return GroupMeta(
                group: group,
                bestStatusPriority: bestPriority,
                earliestEligibleDate: earliestDate,
                primarySpecRank: primarySpecRank
            )
        }

        return metas.sorted { lhs, rhs in
            if prioritizeActive, lhs.bestStatusPriority != rhs.bestStatusPriority {
                return lhs.bestStatusPriority < rhs.bestStatusPriority
            }

            switch mode {
            case .usageCount:
                if lhs.group.totalUses != rhs.group.totalUses {
                    return lhs.group.totalUses > rhs.group.totalUses
                }
                if lhs.group.latestDate != rhs.group.latestDate {
                    return lhs.group.latestDate > rhs.group.latestDate
                }
                return compareBrandNames(lhs.group.brand, rhs.group.brand) == .orderedAscending

            case .recentlyUsed:
                let lhsHas = !lhs.group.latestDate.isEmpty
                let rhsHas = !rhs.group.latestDate.isEmpty
                if lhsHas != rhsHas { return lhsHas }
                if lhs.group.latestDate != rhs.group.latestDate {
                    return lhs.group.latestDate > rhs.group.latestDate
                }
                if lhs.group.totalUses != rhs.group.totalUses {
                    return lhs.group.totalUses > rhs.group.totalUses
                }
                return compareBrandNames(lhs.group.brand, rhs.group.brand) == .orderedAscending

            case .mostNeglected:
                let lhsHas = !lhs.earliestEligibleDate.isEmpty
                let rhsHas = !rhs.earliestEligibleDate.isEmpty
                if lhsHas != rhsHas { return lhsHas }
                if lhs.earliestEligibleDate != rhs.earliestEligibleDate {
                    return lhs.earliestEligibleDate < rhs.earliestEligibleDate
                }
                if lhs.group.totalUses != rhs.group.totalUses {
                    return lhs.group.totalUses < rhs.group.totalUses
                }
                return compareBrandNames(lhs.group.brand, rhs.group.brand) == .orderedAscending

            case .nameAZ:
                return compareBrandNames(lhs.group.brand, rhs.group.brand) == .orderedAscending

            case .specType:
                if lhs.primarySpecRank != rhs.primarySpecRank {
                    return lhs.primarySpecRank < rhs.primarySpecRank
                }
                if lhs.group.totalUses != rhs.group.totalUses {
                    return lhs.group.totalUses > rhs.group.totalUses
                }
                return compareBrandNames(lhs.group.brand, rhs.group.brand) == .orderedAscending
            }
        }
        .map(\.group)
    }
}

// MARK: - 合并目标智能推荐、模糊过滤与分组规划

enum GearMergeTargetSortMode: String, CaseIterable, Identifiable {
    case recommended
    case uses
    case recent
    case nameAZ
    case specType

    var id: String { rawValue }

    var label: String {
        switch self {
        case .recommended: return L10n.t("推荐优先", "Recommended")
        case .uses: return L10n.t("使用次数", "Most Used")
        case .recent: return L10n.t("最近使用", "Recently Used")
        case .nameAZ: return L10n.t("名称 A–Z", "Name A–Z")
        case .specType: return L10n.t("类型", "Type")
        }
    }
}

enum GearMergeRecommendationReason: Hashable {
    case sameBrandAndSimilar
    case sameBrand
    case similarName

    var badgeText: String {
        switch self {
        case .sameBrandAndSimilar: return L10n.t("同品牌 · 高相似", "Same Brand · Similar")
        case .sameBrand: return L10n.t("同品牌", "Same Brand")
        case .similarName: return L10n.t("名称相似", "Similar Name")
        }
    }
}

struct GearMergeCandidate: Identifiable, Hashable {
    var id: String { item.id }
    let item: GearItem
    let isSameBrand: Bool
    let nameSimilarity: Double
    let score: Double
    let conflictReason: String?
    let recommendationReason: GearMergeRecommendationReason?
}

struct GearMergeTargetBrandSection: Identifiable, Hashable {
    var id: String { "\(brand)|\(isInactiveSection ? "inactive" : "active")" }
    let brand: String
    let items: [GearMergeCandidate]
    let isInactiveSection: Bool
}

struct GearMergeTargetPlan: Hashable {
    let recommended: [GearMergeCandidate]
    let brandSections: [GearMergeTargetBrandSection]
    let flatCandidates: [GearMergeCandidate]
    let totalMatchCount: Int
}

enum GearMergeTargetRecommender {
    private static let similarityThreshold: Double = 0.35

    private static func isConcreteBrand(_ brand: String) -> Bool {
        let trimmed = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != "品牌未注明" && trimmed != "无品牌" && trimmed != "仿刀"
    }

    static func isSameConcreteBrand(_ lhs: String, _ rhs: String) -> Bool {
        guard isConcreteBrand(lhs), isConcreteBrand(rhs) else { return false }
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return a == b
    }

    private static func normalizeForSimilarity(_ raw: String) -> (compact: String, tokens: Set<String>) {
        let folded = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "×", with: "x")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))

        var compactScalars: [UnicodeScalar] = []
        var tokens: Set<String> = []
        var currentASCII = ""
        var currentHan = ""

        func flushBuffers() {
            if !currentASCII.isEmpty {
                tokens.insert(currentASCII)
                currentASCII.removeAll(keepingCapacity: true)
            }
            if !currentHan.isEmpty {
                tokens.insert(currentHan)
                if currentHan.count > 1 {
                    for ch in currentHan {
                        tokens.insert(String(ch))
                    }
                }
                currentHan.removeAll(keepingCapacity: true)
            }
        }

        for scalar in folded.unicodeScalars {
            let v = scalar.value
            let isHan = (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
            if isHan {
                if !currentASCII.isEmpty {
                    tokens.insert(currentASCII)
                    currentASCII.removeAll(keepingCapacity: true)
                }
                compactScalars.append(scalar)
                currentHan.unicodeScalars.append(scalar)
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !currentHan.isEmpty {
                    flushBuffers()
                }
                compactScalars.append(scalar)
                currentASCII.unicodeScalars.append(scalar)
            } else {
                flushBuffers()
            }
        }
        flushBuffers()

        return (String(String.UnicodeScalarView(compactScalars)), tokens)
    }

    private static func bigramDice(_ a: [Character], _ b: [Character]) -> Double {
        guard a.count >= 2, b.count >= 2 else { return 0 }
        var countsA: [String: Int] = [:]
        countsA.reserveCapacity(a.count - 1)
        for i in 0..<(a.count - 1) {
            let gram = String([a[i], a[i + 1]])
            countsA[gram, default: 0] += 1
        }
        var overlap = 0
        for i in 0..<(b.count - 1) {
            let gram = String([b[i], b[i + 1]])
            if let remaining = countsA[gram], remaining > 0 {
                overlap += 1
                countsA[gram] = remaining - 1
            }
        }
        return Double(2 * overlap) / Double((a.count - 1) + (b.count - 1))
    }

    private static func normalizedLevenshtein(_ a: [Character], _ b: [Character]) -> Double {
        let m = a.count
        let n = b.count
        guard m > 0, n > 0 else { return 0 }
        guard m <= 64, n <= 64 else { return 0 }
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            let ca = a[i - 1]
            for j in 1...n {
                let cost = ca == b[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )
            }
            swap(&prev, &curr)
        }
        let dist = prev[n]
        return max(0, 1.0 - Double(dist) / Double(max(m, n)))
    }

    /// 计算两个器材名称字符串的归一化相似度（0.0...1.0）
    static func nameSimilarity(between lhs: String, and rhs: String) -> Double {
        let normA = normalizeForSimilarity(lhs)
        let normB = normalizeForSimilarity(rhs)
        guard !normA.compact.isEmpty, !normB.compact.isEmpty else { return 0 }
        if normA.compact == normB.compact { return 1.0 }

        let charsA = Array(normA.compact)
        let charsB = Array(normB.compact)
        let minLen = min(charsA.count, charsB.count)
        let maxLen = max(charsA.count, charsB.count)

        var containment: Double = 0
        if minLen >= 2, normA.compact.contains(normB.compact) || normB.compact.contains(normA.compact) {
            containment = 0.58 + 0.38 * (Double(minLen) / Double(maxLen))
        }

        var tokenScore: Double = 0
        if !normA.tokens.isEmpty && !normB.tokens.isEmpty {
            let inter = normA.tokens.intersection(normB.tokens).count
            if inter > 0 {
                let union = normA.tokens.union(normB.tokens).count
                let jaccard = Double(inter) / Double(max(1, union))
                let overlap = Double(inter) / Double(max(1, min(normA.tokens.count, normB.tokens.count)))
                tokenScore = 0.55 * jaccard + 0.45 * overlap
            }
        }

        let dice = bigramDice(charsA, charsB)
        let lev = normalizedLevenshtein(charsA, charsB)
        let blended = 0.48 * tokenScore + 0.32 * lev + 0.20 * dice
        return min(1.0, max(containment, blended, lev * 0.92, dice * 0.88))
    }

    private static func rawKeySuffix(_ rawKey: String) -> String {
        if let idx = rawKey.firstIndex(of: "|") {
            return String(rawKey[rawKey.index(after: idx)...])
        }
        return rawKey
    }

    static func itemNameSimilarity(source: GearItem, candidate: GearItem) -> Double {
        var best: Double = 0
        let directPairs: [(String, String)] = [
            (source.model, candidate.model),
            (source.name, candidate.name),
            (source.canonicalDisplayName, candidate.canonicalDisplayName),
            (source.model, candidate.name),
            (source.name, candidate.model)
        ]
        for (a, b) in directPairs where !a.isEmpty && !b.isEmpty {
            let sim = nameSimilarity(between: a, and: b)
            if sim > best { best = sim }
            if best >= 0.999 { return 1.0 }
        }
        for srk in source.rawKeys {
            let sVal = rawKeySuffix(srk)
            for crk in candidate.rawKeys {
                let cVal = rawKeySuffix(crk)
                let sim = nameSimilarity(between: sVal, and: cVal)
                if sim > best { best = sim }
            }
            let simToCand = nameSimilarity(between: sVal, and: candidate.canonicalDisplayName)
            if simToCand > best { best = simToCand }
        }
        return best
    }

    private static func isSubsequence(_ needle: [Character], in haystack: [Character]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        var i = 0
        for ch in haystack {
            if ch == needle[i] {
                i += 1
                if i == needle.count { return true }
            }
        }
        return false
    }

    /// 模糊搜索匹配：支持品牌、型号、完整名称、规范名、原始写法、手柄/材质/规格，及多词与紧凑子序列过滤
    static func matchesQuery(_ item: GearItem, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let fields: [String] = [
            item.brand,
            L10n.brandDisplay(item.brand),
            item.model,
            item.name,
            item.canonicalDisplayName,
            item.handleBrand ?? "",
            item.material ?? "",
            item.material.map(L10n.materialDisplay) ?? "",
            item.gapOrSpec ?? "",
            item.notes ?? ""
        ] + item.rawKeys.map(rawKeySuffix)

        let loweredFields = fields
            .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
            .filter { !$0.isEmpty }
        let compactFields = loweredFields.map { GearKnowledgeBase.normalizeKey($0) }

        let tokens = trimmed
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        if tokens.allSatisfy({ token in
            let compactToken = GearKnowledgeBase.normalizeKey(token)
            return loweredFields.contains(where: { $0.contains(token) })
                || (!compactToken.isEmpty && compactFields.contains(where: { $0.contains(compactToken) }))
        }) {
            return true
        }

        // 紧凑子序列模糊匹配（如输入 "wfwr2" 命中 "Wolfman WR2"）
        let compactQuery = GearKnowledgeBase.normalizeKey(trimmed)
        if compactQuery.count >= 2 {
            let needle = Array(compactQuery)
            let combined = Array(GearKnowledgeBase.normalizeKey("\(item.brand) \(item.model) \(item.name)"))
            if isSubsequence(needle, in: combined) {
                return true
            }
            for rk in item.rawKeys {
                if isSubsequence(needle, in: Array(GearKnowledgeBase.normalizeKey(rawKeySuffix(rk)))) {
                    return true
                }
            }
        }
        return false
    }

    static func evaluate(source: GearItem, candidate: GearItem) -> GearMergeCandidate {
        let sameBrand = isSameConcreteBrand(source.brand, candidate.brand)
        let sim = itemNameSimilarity(source: source, candidate: candidate)
        let conflict = GearMergeGuard.conflictReason(source: source, target: candidate)

        let statusBonus: Double
        switch candidate.status.searchPriority {
        case 0: statusBonus = 0.06
        case 1: statusBonus = 0.02
        default: statusBonus = 0.0
        }
        let usageBonus = min(0.08, log1p(Double(max(0, candidate.count))) * 0.02)
        let score = (sameBrand ? 0.45 : 0.0) + sim + statusBonus + usageBonus

        let reason: GearMergeRecommendationReason?
        if sameBrand && sim >= similarityThreshold {
            reason = .sameBrandAndSimilar
        } else if sameBrand {
            reason = .sameBrand
        } else if sim >= similarityThreshold {
            reason = .similarName
        } else {
            reason = nil
        }

        return GearMergeCandidate(
            item: candidate,
            isSameBrand: sameBrand,
            nameSimilarity: sim,
            score: score,
            conflictReason: conflict,
            recommendationReason: reason
        )
    }

    static func recommendedTargets(
        for source: GearItem,
        from candidates: [GearItem],
        limit: Int = 5
    ) -> [GearMergeCandidate] {
        guard limit > 0 else { return [] }
        let qualified = candidates
            .filter { $0.id != source.id }
            .map { evaluate(source: source, candidate: $0) }
            .filter { $0.recommendationReason != nil }

        return Array(qualified.sorted(by: recommendedOrder).prefix(limit))
    }

    private static func recommendedOrder(_ lhs: GearMergeCandidate, _ rhs: GearMergeCandidate) -> Bool {
        // 无物理规格冲突的候选优先于有冲突的候选
        let lhsConflict = lhs.conflictReason != nil
        let rhsConflict = rhs.conflictReason != nil
        if lhsConflict != rhsConflict { return !lhsConflict }

        if abs(lhs.score - rhs.score) > 0.001 {
            return lhs.score > rhs.score
        }
        if lhs.item.status.searchPriority != rhs.item.status.searchPriority {
            return lhs.item.status.searchPriority < rhs.item.status.searchPriority
        }
        if lhs.item.count != rhs.item.count {
            return lhs.item.count > rhs.item.count
        }
        if lhs.item.lastUsedDate != rhs.item.lastUsedDate {
            return lhs.item.lastUsedDate > rhs.item.lastUsedDate
        }
        return GearOrdering.compareItemNames(lhs.item, rhs.item) == .orderedAscending
    }

    static func buildPlan(
        for source: GearItem,
        from candidates: [GearItem],
        query: String,
        sortMode: GearMergeTargetSortMode,
        recommendationLimit: Int = 5
    ) -> GearMergeTargetPlan {
        let filteredItems = candidates.filter { $0.id != source.id && matchesQuery($0, query: query) }
        let evaluated = filteredItems.map { evaluate(source: source, candidate: $0) }
        let evalByID = Dictionary(uniqueKeysWithValues: evaluated.map { ($0.id, $0) })

        switch sortMode {
        case .recommended:
            let recommended = Array(
                evaluated
                    .filter { $0.recommendationReason != nil }
                    .sorted(by: recommendedOrder)
                    .prefix(recommendationLimit)
            )
            let recIDs = Set(recommended.map(\.id))
            let remainderItems = filteredItems.filter { !recIDs.contains($0.id) }
            let sections = buildBrandSections(
                items: remainderItems,
                evalByID: evalByID,
                sortMode: .usageCount
            )
            return GearMergeTargetPlan(
                recommended: recommended,
                brandSections: sections,
                flatCandidates: [],
                totalMatchCount: filteredItems.count
            )

        case .nameAZ:
            let sections = buildBrandSections(
                items: filteredItems,
                evalByID: evalByID,
                sortMode: .nameAZ
            )
            return GearMergeTargetPlan(
                recommended: [],
                brandSections: sections,
                flatCandidates: [],
                totalMatchCount: filteredItems.count
            )

        case .uses:
            let sorted = GearOrdering.sortItems(filteredItems, by: .usageCount, prioritizeActive: true)
                .compactMap { evalByID[$0.id] }
            return GearMergeTargetPlan(
                recommended: [],
                brandSections: [],
                flatCandidates: sorted,
                totalMatchCount: filteredItems.count
            )

        case .recent:
            let sorted = GearOrdering.sortItems(filteredItems, by: .recentlyUsed, prioritizeActive: true)
                .compactMap { evalByID[$0.id] }
            return GearMergeTargetPlan(
                recommended: [],
                brandSections: [],
                flatCandidates: sorted,
                totalMatchCount: filteredItems.count
            )

        case .specType:
            let sorted = GearOrdering.sortItems(filteredItems, by: .specType, prioritizeActive: true)
                .compactMap { evalByID[$0.id] }
            return GearMergeTargetPlan(
                recommended: [],
                brandSections: [],
                flatCandidates: sorted,
                totalMatchCount: filteredItems.count
            )
        }
    }

    private static func buildBrandSections(
        items: [GearItem],
        evalByID: [String: GearMergeCandidate],
        sortMode: GearSortMode
    ) -> [GearMergeTargetBrandSection] {
        let groups = GearOrdering.brandGroups(for: items, by: sortMode, prioritizeActive: true)
        return groups.map { group in
            let cands = group.items.compactMap { evalByID[$0.id] }
            let allInactive = !cands.isEmpty && cands.allSatisfy { $0.item.status.searchPriority >= 2 }
            return GearMergeTargetBrandSection(
                brand: group.brand,
                items: cands,
                isInactiveSection: allInactive
            )
        }
    }
}

// MARK: - 统计页「刀 + 刀片搭配」分级选刀菜单模型

enum ComboRazorSortMode: String, CaseIterable, Identifiable {
    case uses
    case recent
    case nameAZ
    case razorType
    case painlessRate
    case bbsRate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .uses: return L10n.t("使用次数", "Most Used")
        case .recent: return L10n.t("最近使用", "Recently Used")
        case .nameAZ: return L10n.t("名称 A–Z", "Name A–Z")
        case .razorType: return L10n.t("刀型", "Razor Type")
        case .painlessRate: return L10n.t("无痛率", "Painless Rate")
        case .bbsRate: return L10n.t("BBS 率", "BBS Rate")
        }
    }
}

struct ComboRazorOption: Identifiable, Hashable {
    var id: String { identity.key }
    let identity: GearIdentity
    let brand: String
    let modelLabel: String
    let fullLabel: String
    let comboUses: Int
    let lastUsedDate: String
    let status: GearStatus
    let razorType: RazorType?
    let painlessRate: Double?
    let validIrritationCount: Int
    let bbsRate: Double?
    let validResultCount: Int

    var isInactive: Bool {
        status.searchPriority >= 2
    }
}

struct ComboRazorBrandGroup: Identifiable, Hashable {
    var id: String { brand }
    let brand: String
    let options: [ComboRazorOption]
    let totalComboUses: Int
    let latestDate: String
    let allInactive: Bool
}

struct ComboRazorMenuModel: Hashable {
    let allOptions: [ComboRazorOption]
    let recentTop5: [ComboRazorOption]
    let activeBrandGroups: [ComboRazorBrandGroup]
    let inactiveBrandGroups: [ComboRazorBrandGroup]
}

enum ComboRazorMenuBuilder {
    private struct Agg {
        var identity: GearIdentity
        var brand: String
        var fallbackName: String
        var fallbackSpecSuffix: String
        var comboUses: Int = 0
        var comboValidIrr: Int = 0
        var comboPainless: Int = 0
        var comboValidRes: Int = 0
        var comboBBS: Int = 0
    }

    static func build(
        comboStats: [RazorBladeComboStat],
        razorComfortStats: [GearComfortStat],
        catalog: GearCatalogSnapshot,
        sortMode: ComboRazorSortMode
    ) -> ComboRazorMenuModel {
        var aggByID: [GearIdentity: Agg] = [:]
        for stat in comboStats {
            var cur = aggByID[stat.razorIdentity] ?? Agg(
                identity: stat.razorIdentity,
                brand: stat.razorBrand,
                fallbackName: stat.razorName,
                fallbackSpecSuffix: stat.razorSpecSuffix
            )
            cur.comboUses += stat.uses
            cur.comboValidIrr += stat.validIrritationCount
            cur.comboPainless += stat.painlessCount
            cur.comboValidRes += stat.validResultCount
            cur.comboBBS += stat.bbsCount
            aggByID[stat.razorIdentity] = cur
        }

        let comfortByID = Dictionary(uniqueKeysWithValues: razorComfortStats.map { ($0.identity, $0) })

        // 第一遍收集基础信息以检测同品牌同名变体冲突
        struct RawEntry {
            let agg: Agg
            let item: GearItem?
            let brand: String
            let baseModel: String
        }
        let rawEntries: [RawEntry] = aggByID.values.map { agg in
            let item = catalog.item(for: agg.identity)
            let rawBrand = (item?.brand ?? agg.brand).trimmingCharacters(in: .whitespacesAndNewlines)
            let brand = rawBrand.isEmpty ? "品牌未注明" : rawBrand
            let baseModel: String = {
                if let item {
                    let m = item.model.trimmingCharacters(in: .whitespacesAndNewlines)
                    return m.isEmpty ? item.name : m
                }
                let n = agg.fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !GearOrdering.isPlaceholderBrand(brand), brand != "仿刀",
                   n.lowercased().hasPrefix(brand.lowercased()) {
                    let stripped = n.dropFirst(brand.count).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !stripped.isEmpty { return stripped }
                }
                return n
            }()
            return RawEntry(agg: agg, item: item, brand: brand, baseModel: baseModel)
        }

        var modelCountsByBrand: [String: [String: Int]] = [:]
        for entry in rawEntries {
            let normModel = GearKnowledgeBase.normalizeKey(entry.baseModel)
            modelCountsByBrand[entry.brand, default: [:]][normModel, default: 0] += 1
        }

        let options: [ComboRazorOption] = rawEntries.map { entry in
            let agg = entry.agg
            let item = entry.item
            let normModel = GearKnowledgeBase.normalizeKey(entry.baseModel)
            let hasCollision = (modelCountsByBrand[entry.brand]?[normModel] ?? 0) > 1

            let modelLabel: String = {
                guard hasCollision else { return entry.baseModel }
                if let item {
                    var extras: [String] = []
                    if let mat = item.material?.trimmingCharacters(in: .whitespacesAndNewlines), !mat.isEmpty,
                       !entry.baseModel.lowercased().contains(mat.lowercased()) {
                        extras.append(L10n.materialDisplay(mat))
                    }
                    if let pt = item.plateType, !entry.baseModel.uppercased().contains(pt.rawValue) {
                        extras.append(pt.rawValue)
                    }
                    if let gap = GearSpecFormatter.shortSpecTag(item.gapOrSpec),
                       !entry.baseModel.lowercased().contains(gap.lowercased()) {
                        extras.append(gap)
                    }
                    if !extras.isEmpty {
                        return "\(entry.baseModel) (\(extras.joined(separator: " ")))"
                    }
                } else if !agg.fallbackSpecSuffix.isEmpty {
                    return "\(entry.baseModel) (\(agg.fallbackSpecSuffix))"
                }
                return entry.baseModel
            }()

            let brandDisplay = L10n.brandDisplay(entry.brand)
            let isGeneric = GearOrdering.isPlaceholderBrand(entry.brand) || entry.brand == "仿刀"
            let fullLabel: String
            if isGeneric || modelLabel.lowercased().hasPrefix(brandDisplay.lowercased()) {
                fullLabel = modelLabel
            } else {
                fullLabel = "\(brandDisplay) \(modelLabel)"
            }

            let comfort = comfortByID[agg.identity]
            let validIrr: Int
            let painlessRate: Double?
            if let c = comfort, c.validIrritationCount > 0 {
                validIrr = c.validIrritationCount
                painlessRate = c.painlessRate
            } else if agg.comboValidIrr > 0 {
                validIrr = agg.comboValidIrr
                painlessRate = Double(agg.comboPainless) / Double(agg.comboValidIrr)
            } else {
                validIrr = 0
                painlessRate = nil
            }

            let validRes: Int
            let bbsRate: Double?
            if let c = comfort, c.validResultCount > 0 {
                validRes = c.validResultCount
                bbsRate = c.bbsRate
            } else if agg.comboValidRes > 0 {
                validRes = agg.comboValidRes
                bbsRate = Double(agg.comboBBS) / Double(agg.comboValidRes)
            } else {
                validRes = 0
                bbsRate = nil
            }

            let resolvedType = item?.razorType ?? GearKnowledgeBase.inferRazorType(from: fullLabel)

            return ComboRazorOption(
                identity: agg.identity,
                brand: entry.brand,
                modelLabel: modelLabel,
                fullLabel: fullLabel,
                comboUses: agg.comboUses,
                lastUsedDate: item?.lastUsedDate ?? "",
                status: item?.status ?? .active,
                razorType: resolvedType,
                painlessRate: painlessRate,
                validIrritationCount: validIrr,
                bbsRate: bbsRate,
                validResultCount: validRes
            )
        }

        // 最近用过 Top 5（优先按最近使用日期降序，其次按搭配次数降序）
        let recentTop5 = Array(
            options
                .sorted { lhs, rhs in
                    let lHas = !lhs.lastUsedDate.isEmpty
                    let rHas = !rhs.lastUsedDate.isEmpty
                    if lHas != rHas { return lHas }
                    if lhs.lastUsedDate != rhs.lastUsedDate { return lhs.lastUsedDate > rhs.lastUsedDate }
                    if lhs.comboUses != rhs.comboUses { return lhs.comboUses > rhs.comboUses }
                    return lhs.fullLabel.localizedStandardCompare(rhs.fullLabel) == .orderedAscending
                }
                .prefix(5)
        )

        // 按品牌分组，并分别排序组内与组间（已出/停用沉底）
        let grouped = Dictionary(grouping: options, by: \.brand)
        let brandGroups: [ComboRazorBrandGroup] = grouped.map { brand, list in
            let sortedOptions = list.sorted { areOptionsInOrder($0, $1, by: sortMode) }
            let allInactive = !sortedOptions.isEmpty && sortedOptions.allSatisfy(\.isInactive)
            let activeOrAll = allInactive ? sortedOptions : sortedOptions.filter { !$0.isInactive }
            return ComboRazorBrandGroup(
                brand: brand,
                options: sortedOptions,
                totalComboUses: activeOrAll.reduce(0) { $0 + $1.comboUses },
                latestDate: activeOrAll.map(\.lastUsedDate).max() ?? "",
                allInactive: allInactive
            )
        }

        let activeBrandGroups = brandGroups
            .filter { !$0.allInactive }
            .sorted { areGroupsInOrder($0, $1, by: sortMode) }
        let inactiveBrandGroups = brandGroups
            .filter(\.allInactive)
            .sorted { areGroupsInOrder($0, $1, by: sortMode) }

        return ComboRazorMenuModel(
            allOptions: options.sorted { areOptionsInOrder($0, $1, by: sortMode) },
            recentTop5: recentTop5,
            activeBrandGroups: activeBrandGroups,
            inactiveBrandGroups: inactiveBrandGroups
        )
    }

    private static func razorTypeRank(_ rt: RazorType?) -> Int {
        guard let rt, let idx = RazorType.allCases.firstIndex(of: rt) else {
            return RazorType.allCases.count
        }
        return idx
    }

    static func areOptionsInOrder(_ lhs: ComboRazorOption, _ rhs: ComboRazorOption, by mode: ComboRazorSortMode) -> Bool {
        // 已出/停用沉底
        if lhs.status.searchPriority != rhs.status.searchPriority {
            return lhs.status.searchPriority < rhs.status.searchPriority
        }

        switch mode {
        case .uses:
            if lhs.comboUses != rhs.comboUses { return lhs.comboUses > rhs.comboUses }
            if lhs.lastUsedDate != rhs.lastUsedDate { return lhs.lastUsedDate > rhs.lastUsedDate }
            return compareOptionNames(lhs, rhs)

        case .recent:
            let lHas = !lhs.lastUsedDate.isEmpty
            let rHas = !rhs.lastUsedDate.isEmpty
            if lHas != rHas { return lHas }
            if lhs.lastUsedDate != rhs.lastUsedDate { return lhs.lastUsedDate > rhs.lastUsedDate }
            if lhs.comboUses != rhs.comboUses { return lhs.comboUses > rhs.comboUses }
            return compareOptionNames(lhs, rhs)

        case .nameAZ:
            return compareOptionNames(lhs, rhs)

        case .razorType:
            let lr = razorTypeRank(lhs.razorType)
            let rr = razorTypeRank(rhs.razorType)
            if lr != rr { return lr < rr }
            if lhs.comboUses != rhs.comboUses { return lhs.comboUses > rhs.comboUses }
            return compareOptionNames(lhs, rhs)

        case .painlessRate:
            let lHas = lhs.painlessRate != nil
            let rHas = rhs.painlessRate != nil
            if lHas != rHas { return lHas }
            if let la = lhs.painlessRate, let rb = rhs.painlessRate, abs(la - rb) > 0.001 {
                return la > rb
            }
            if lhs.validIrritationCount != rhs.validIrritationCount {
                return lhs.validIrritationCount > rhs.validIrritationCount
            }
            if lhs.comboUses != rhs.comboUses { return lhs.comboUses > rhs.comboUses }
            return compareOptionNames(lhs, rhs)

        case .bbsRate:
            let lHas = lhs.bbsRate != nil
            let rHas = rhs.bbsRate != nil
            if lHas != rHas { return lHas }
            if let la = lhs.bbsRate, let rb = rhs.bbsRate, abs(la - rb) > 0.001 {
                return la > rb
            }
            if lhs.validResultCount != rhs.validResultCount {
                return lhs.validResultCount > rhs.validResultCount
            }
            if lhs.comboUses != rhs.comboUses { return lhs.comboUses > rhs.comboUses }
            return compareOptionNames(lhs, rhs)
        }
    }

    private static func compareOptionNames(_ lhs: ComboRazorOption, _ rhs: ComboRazorOption) -> Bool {
        let brandCmp = GearOrdering.compareBrandNames(lhs.brand, rhs.brand)
        if brandCmp != .orderedSame { return brandCmp == .orderedAscending }
        let modelCmp = lhs.modelLabel.localizedStandardCompare(rhs.modelLabel)
        if modelCmp != .orderedSame { return modelCmp == .orderedAscending }
        return lhs.id < rhs.id
    }

    private static func areGroupsInOrder(_ lhs: ComboRazorBrandGroup, _ rhs: ComboRazorBrandGroup, by mode: ComboRazorSortMode) -> Bool {
        switch mode {
        case .uses:
            if lhs.totalComboUses != rhs.totalComboUses { return lhs.totalComboUses > rhs.totalComboUses }
            if lhs.latestDate != rhs.latestDate { return lhs.latestDate > rhs.latestDate }
            return GearOrdering.compareBrandNames(lhs.brand, rhs.brand) == .orderedAscending

        case .recent:
            let lHas = !lhs.latestDate.isEmpty
            let rHas = !rhs.latestDate.isEmpty
            if lHas != rHas { return lHas }
            if lhs.latestDate != rhs.latestDate { return lhs.latestDate > rhs.latestDate }
            if lhs.totalComboUses != rhs.totalComboUses { return lhs.totalComboUses > rhs.totalComboUses }
            return GearOrdering.compareBrandNames(lhs.brand, rhs.brand) == .orderedAscending

        case .nameAZ:
            return GearOrdering.compareBrandNames(lhs.brand, rhs.brand) == .orderedAscending

        case .razorType:
            let lr = lhs.options.first.map { razorTypeRank($0.razorType) } ?? RazorType.allCases.count
            let rr = rhs.options.first.map { razorTypeRank($0.razorType) } ?? RazorType.allCases.count
            if lr != rr { return lr < rr }
            if lhs.totalComboUses != rhs.totalComboUses { return lhs.totalComboUses > rhs.totalComboUses }
            return GearOrdering.compareBrandNames(lhs.brand, rhs.brand) == .orderedAscending

        case .painlessRate:
            let la = lhs.options.first?.painlessRate
            let rb = rhs.options.first?.painlessRate
            if (la != nil) != (rb != nil) { return la != nil }
            if let la, let rb, abs(la - rb) > 0.001 { return la > rb }
            if lhs.totalComboUses != rhs.totalComboUses { return lhs.totalComboUses > rhs.totalComboUses }
            return GearOrdering.compareBrandNames(lhs.brand, rhs.brand) == .orderedAscending

        case .bbsRate:
            let la = lhs.options.first?.bbsRate
            let rb = rhs.options.first?.bbsRate
            if (la != nil) != (rb != nil) { return la != nil }
            if let la, let rb, abs(la - rb) > 0.001 { return la > rb }
            if lhs.totalComboUses != rhs.totalComboUses { return lhs.totalComboUses > rhs.totalComboUses }
            return GearOrdering.compareBrandNames(lhs.brand, rhs.brand) == .orderedAscending
        }
    }
}
