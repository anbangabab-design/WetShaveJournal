import Foundation

struct GearIdentity: Hashable {
    let category: GearCategory
    let brand: String
    let name: String
    let variant: String

    var key: String {
        "\(category.rawValue)|\(brand)|\(name)|\(variant)"
    }

    init(category: GearCategory, override: GearOverride) {
        self.category = category
        brand = override.brand.lowercased()
        name = override.name.lowercased()
        variant = GearCatalogService.variantSignature(category: category, override: override)
    }

    init(item: GearItem) {
        self.init(category: item.category, override: GearOverride.from(item: item))
    }
}

struct GearUse: Identifiable, Equatable {
    let entryID: String
    let date: String
    let ordinal: Int

    var id: String { entryID }
}

struct BrandUse: Identifiable, Equatable {
    let entryID: String
    let date: String
    var gearNames: [String]

    var id: String { entryID }
}

/// 器材聚合衍生快照（与 JournalStore.revision 绑定，单次扫描构建全部分类与品牌分组，消除 SwiftUI 渲染期重复全量扫描）
struct GearCatalogSnapshot {
    var revision: UInt64
    var itemsByCategory: [GearCategory: [GearItem]]
    var brandGroupsByCategory: [GearCategory: [BrandGroup]]
    var pendingItems: [GearItem]
    var catalogNamesByCategory: [GearCategory: [String]]
    fileprivate let usageHistoryByItemID: [String: [GearUse]]
    fileprivate let usageOrdinalsByEntryID: [String: [GearIdentity: Int]]
    let itemsByDisplayName: [GearCategory: [String: [GearItem]]]
    fileprivate let itemsByIdentity: [GearIdentity: GearItem]

    func item(for identity: GearIdentity) -> GearItem? {
        itemsByIdentity[identity]
    }

    func usageHistory(for item: GearItem) -> [GearUse] {
        usageHistoryByItemID[item.id] ?? []
    }

    func usageHistory(for group: BrandGroup) -> [BrandUse] {
        var usesByEntry: [String: BrandUse] = [:]
        for item in group.items {
            let uses = usageHistory(for: item)
            guard !uses.isEmpty else { continue }
            let name = GearCatalogService.autocompleteInsertText(for: item, in: group.items)
            for use in uses {
                usesByEntry[use.entryID, default: BrandUse(entryID: use.entryID, date: use.date, gearNames: [])]
                    .gearNames.append(name)
            }
        }
        return usesByEntry.values.sorted {
            $0.date == $1.date ? $0.entryID < $1.entryID : $0.date > $1.date
        }
    }

    func usageOrdinal(entryID: String, identity: GearIdentity) -> Int? {
        usageOrdinalsByEntryID[entryID]?[identity]
    }

    func items(for category: GearCategory) -> [GearItem] {
        itemsByCategory[category] ?? []
    }

    func brandGroups(for category: GearCategory) -> [BrandGroup] {
        brandGroupsByCategory[category] ?? []
    }

    static let empty = GearCatalogSnapshot(
        revision: 0,
        itemsByCategory: [:],
        brandGroupsByCategory: [:],
        pendingItems: [],
        catalogNamesByCategory: [:],
        usageHistoryByItemID: [:],
        usageOrdinalsByEntryID: [:],
        itemsByDisplayName: [:],
        itemsByIdentity: [:]
    )
}

/// 纯函数器材解析、索引聚合、检索与 CSV 导出服务
enum GearCatalogService {
    private struct Agg {
        let brand: String
        var override: GearOverride
        var rawKeys: Set<String> = []
        var isPending = false
        var uses: [(entryID: String, date: String)] = []
    }

    static func resolveGear(category: GearCategory, rawValue: String, in db: JournalDatabase) -> (key: String, override: GearOverride) {
        let effectiveRaw: String
        switch category {
        case .blade:
            effectiveRaw = GearKnowledgeBase.parseBladeUsage(rawValue).baseName
        case .bowl:
            effectiveRaw = GearKnowledgeBase.extractBowlName(from: rawValue) ?? rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        default:
            effectiveRaw = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let norm = GearKnowledgeBase.normalizeKey(effectiveRaw)
        let fullKey = "\(category.rawValue)|\(norm)"

        if var existing = db.overrides[fullKey] {
            existing.status = GearStatus.normalized(existing.status, for: category)
            if category == .blade, existing.bladeType == nil {
                existing.bladeType = GearKnowledgeBase.inferBladeType(from: existing.name)
            }
            return (fullKey, existing)
        }

        // 若输入为某件已有器材的规范显示名（如点选「Feather New Hi-Stainless」而旧规则键为「刀片|featherde」），
        // 反向映射至唯一匹配的既有 override，避免器材库与统计引擎分裂出重复条目
        let prefix = "\(category.rawValue)|"
        var matchedIdentity: GearIdentity? = nil
        var matchedOverride: GearOverride? = nil
        var isAmbiguous = false
        for (k, ov) in db.overrides where k.hasPrefix(prefix) {
            let nameNorm = GearKnowledgeBase.normalizeKey(ov.name)
            let canonicalNorm = GearKnowledgeBase.normalizeKey(ov.canonicalDisplayName)
            guard nameNorm == norm || canonicalNorm == norm else { continue }
            var hydrated = ov
            hydrated.status = GearStatus.normalized(hydrated.status, for: category)
            if category == .blade, hydrated.bladeType == nil {
                hydrated.bladeType = GearKnowledgeBase.inferBladeType(from: hydrated.name)
            }
            let identity = GearIdentity(category: category, override: hydrated)
            if let prevId = matchedIdentity {
                if prevId != identity {
                    isAmbiguous = true
                    break
                }
            } else {
                matchedIdentity = identity
                matchedOverride = hydrated
            }
        }
        if !isAmbiguous, let resolvedExisting = matchedOverride {
            return (fullKey, resolvedExisting)
        }

        let inferred = GearKnowledgeBase.inferDefaultOverride(rawName: effectiveRaw, category: category)
        return (fullKey, inferred)
    }

    /// 联想菜单点选后填入输入框的规范显示名（所见即所得；同品牌同型号存在多规格变体时自动附加区分规格）
    static func autocompleteInsertText(for item: GearItem, in allItems: [GearItem]) -> String {
        let base = item.canonicalDisplayName
        let baseNorm = GearKnowledgeBase.normalizeKey(base)
        let hasCollision = allItems.contains { other in
            other.id != item.id && GearKnowledgeBase.normalizeKey(other.canonicalDisplayName) == baseNorm
        }
        guard hasCollision else { return base }

        var extras: [String] = []
        switch item.category {
        case .razor:
            if let mat = item.material?.trimmingCharacters(in: .whitespacesAndNewlines), !mat.isEmpty,
               !base.lowercased().contains(mat.lowercased()) {
                extras.append(mat)
            }
            if let pt = item.plateType, !base.uppercased().contains(pt.rawValue) {
                extras.append(pt.rawValue)
            }
            if let gap = GearSpecFormatter.shortSpecTag(item.gapOrSpec), !base.lowercased().contains(gap.lowercased()) {
                extras.append(gap)
            }
        case .brush:
            if let hb = item.handleBrand?.trimmingCharacters(in: .whitespacesAndNewlines), !hb.isEmpty,
               !base.lowercased().contains(hb.lowercased()) {
                extras.append(hb)
            }
            if let ks = item.knotSize?.trimmingCharacters(in: .whitespacesAndNewlines), !ks.isEmpty,
               !base.lowercased().contains(ks.lowercased()) {
                extras.append(ks)
            }
        case .soap, .afterShave:
            if item.isSample {
                extras.append("小样")
            }
        default:
            break
        }
        return extras.isEmpty ? base : "\(base) (\(extras.joined(separator: " ")))"
    }

    static func variantSignature(category: GearCategory, override ov: GearOverride) -> String {
        switch category {
        case .razor:
            return [
                ov.material?.lowercased() ?? "",
                ov.plateType?.rawValue ?? "",
                (ov.isSlant == true) ? "slant" : "",
                ov.gapOrSpec?.lowercased() ?? ""
            ].joined(separator: "#")
        case .brush:
            return [
                ov.handleBrand?.lowercased() ?? "",
                ov.knotSize?.lowercased() ?? "",
                ov.knotShape?.rawValue ?? "",
                ov.brushMaterial?.rawValue ?? "",
                ov.badgerBand?.rawValue ?? "",
                ov.badgerTreatment?.rawValue ?? ""
            ].joined(separator: "#")
        case .soap, .afterShave:
            return ov.isSample == true ? "sample" : ""
        default:
            return ""
        }
    }

    /// 器材库与 SOTD 详情共用字段来源。只有缺少有效的碗字段时才检查起泡记录。
    static func setupFields(in entry: JournalEntry, database: JournalDatabase) -> [(category: GearCategory, rawValue: String)] {
        var fields: [(category: GearCategory, rawValue: String)] = []
        var lathering: String?
        for field in entry.fields {
            let value = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if field.label == "起泡" {
                lathering = value
            } else if !value.isEmpty, value != "无", value != "-",
                      let category = categoryForFieldLabel(field.label) {
                if category == .brush, let comparison = legacyBrushComparison(value, in: database) {
                    fields.append(contentsOf: comparison.map { (category, $0) })
                } else {
                    fields.append((category, value))
                }
            }
        }
        if !fields.contains(where: { $0.category == .bowl }),
           let lathering,
           let bowl = GearKnowledgeBase.extractBowlName(from: lathering),
           !bowl.isEmpty {
            fields.append((.bowl, bowl))
        }
        return fields
    }

    /// 兼容旧日记中以空格记录的中文刷子简称。仅拆分能唯一对应已确认器材的对比记录。
    static func legacyBrushComparison(_ value: String, in db: JournalDatabase) -> [String]? {
        let tokens = value.split(whereSeparator: \.isWhitespace).map(String.init)
        guard tokens.count > 1,
              tokens.allSatisfy({ $0.range(of: #"^\p{Han}{2,}[0-9]*$"#, options: .regularExpression) != nil }) else {
            return nil
        }
        let prefix = "\(GearCategory.brush.rawValue)|"
        let combinedKey = prefix + tokens.map(GearKnowledgeBase.normalizeKey).joined()
        guard let priorRule = db.overrides[combinedKey], priorRule.isManuallyConfirmed == true else { return nil }

        var matches: [String] = []
        var identities = Set<GearIdentity>()
        for token in tokens {
            let candidates = db.overrides.compactMap { key, rule -> (rawKey: String, identity: GearIdentity)? in
                guard key.hasPrefix(prefix), key != combinedKey, rule.isManuallyConfirmed == true else { return nil }
                let rawKey = String(key.dropFirst(prefix.count))
                guard rawKey.contains(token) else { return nil }
                return (rawKey, GearIdentity(category: .brush, override: rule))
            }
            guard Set(candidates.map(\.identity)).count == 1,
                  let candidate = candidates.min(by: { $0.rawKey < $1.rawKey }),
                  identities.insert(candidate.identity).inserted else { return nil }
            matches.append(candidate.rawKey)
        }
        return identities.contains(GearIdentity(category: .brush, override: priorRule)) ? matches : nil
    }

    /// 单次聚合构建各分类、使用历史和详情页查询索引。
    static func buildSnapshot(from db: JournalDatabase, revision: UInt64) -> GearCatalogSnapshot {
        let buckets = aggregateGear(in: db)
        var itemsByCategory: [GearCategory: [GearItem]] = [:]
        var brandGroupsByCategory: [GearCategory: [BrandGroup]] = [:]
        var pendingItems: [GearItem] = []
        var catalogNamesByCategory: [GearCategory: [String]] = [:]
        var usageHistoryByItemID: [String: [GearUse]] = [:]
        var usageOrdinalsByEntryID: [String: [GearIdentity: Int]] = [:]
        var itemsByIdentity: [GearIdentity: GearItem] = [:]

        for category in GearCategory.allCases {
            let aggregates = buckets[category] ?? [:]
            let finalized = finalizeItems(from: aggregates, category: category)
            let items = finalized.map(\.item)
            itemsByCategory[category] = items
            brandGroupsByCategory[category] = brandGroups(for: items)
            catalogNamesByCategory[category] = items.map(\.name)
            pendingItems.append(contentsOf: items.filter(\.isPending))

            for (identity, item) in finalized {
                itemsByIdentity[identity] = item
                guard let uses = aggregates[identity]?.uses, !uses.isEmpty else { continue }
                usageHistoryByItemID[item.id] = uses.enumerated().map { offset, use in
                    let ordinal = uses.count - offset
                    usageOrdinalsByEntryID[use.entryID, default: [:]][identity] = ordinal
                    return GearUse(entryID: use.entryID, date: use.date, ordinal: ordinal)
                }
            }
        }
        return GearCatalogSnapshot(
            revision: revision,
            itemsByCategory: itemsByCategory,
            brandGroupsByCategory: brandGroupsByCategory,
            pendingItems: pendingItems,
            catalogNamesByCategory: catalogNamesByCategory,
            usageHistoryByItemID: usageHistoryByItemID,
            usageOrdinalsByEntryID: usageOrdinalsByEntryID,
            itemsByDisplayName: itemsByCategory.mapValues { items in
                Dictionary(grouping: items) { GearKnowledgeBase.normalizeKey($0.canonicalDisplayName) }
            },
            itemsByIdentity: itemsByIdentity
        )
    }

    /// 无缓存校验使用同一套提取、别名解析和计数。
    static func gearItems(for category: GearCategory, in db: JournalDatabase) -> [GearItem] {
        let buckets = aggregateGear(in: db, only: category)
        return finalizeItems(from: buckets[category] ?? [:], category: category).map(\.item)
    }

    private static func aggregateGear(
        in db: JournalDatabase,
        only requestedCategory: GearCategory? = nil
    ) -> [GearCategory: [GearIdentity: Agg]] {
        var buckets: [GearCategory: [GearIdentity: Agg]] = [:]
        let pending = Set(db.pending)
        var resolveCache: [GearCategory: [String: (key: String, override: GearOverride)]] = [:]

        func add(_ rawKey: String, _ override: GearOverride, entry: JournalEntry?, to aggregate: inout Agg) {
            aggregate.rawKeys.insert(rawKey)
            aggregate.isPending = aggregate.isPending || pending.contains(rawKey)
            mergeMissingFields(into: &aggregate.override, from: override)
            if let entry {
                aggregate.uses.append((entry.id, entry.date))
            }
        }

        func merge(_ rawKey: String, _ override: GearOverride, as identity: GearIdentity, entry: JournalEntry? = nil) {
            let initial = Agg(brand: override.brand.isEmpty ? "品牌未注明" : override.brand, override: override)
            add(rawKey, override, entry: entry, to: &buckets[identity.category, default: [:]][identity, default: initial])
        }

        for entry in db.entries.sorted(by: JournalEntry.timelineOrder) {
            var seen = Set<GearIdentity>()
            for (category, rawValue) in setupFields(in: entry, database: db)
            where requestedCategory == nil || requestedCategory == category {
                let resolved: (key: String, override: GearOverride)
                if let cached = resolveCache[category]?[rawValue] {
                    resolved = cached
                } else {
                    resolved = resolveGear(category: category, rawValue: rawValue, in: db)
                    resolveCache[category, default: [:]][rawValue] = resolved
                }
                let identity = GearIdentity(category: category, override: resolved.override)
                // 重复字段仍保留原始别名，只跳过本篇的重复计数。
                let isFirstUseInEntry = seen.insert(identity).inserted
                merge(resolved.key, resolved.override, as: identity, entry: isFirstUseInEntry ? entry : nil)
            }
        }

        for (key, rule) in db.overrides {
            guard let separator = key.firstIndex(of: "|"),
                  let category = GearCategory(rawValue: String(key[..<separator])),
                  requestedCategory == nil || requestedCategory == category else { continue }
            var override = rule
            if category == .blade, override.bladeType == nil {
                override.bladeType = GearKnowledgeBase.inferBladeType(from: override.name)
            }
            merge(key, override, as: GearIdentity(category: category, override: override))
        }
        return buckets
    }

    private static func categoryForFieldLabel(_ label: String) -> GearCategory? {
        for cat in GearCategory.allCases {
            let prefix = cat.rawValue
            if label == prefix || (label.hasPrefix(prefix) && label.dropFirst(prefix.count).allSatisfy({ $0.isNumber })) {
                return cat
            }
        }
        return nil
    }

    private static func mergeMissingFields(into dst: inout GearOverride, from src: GearOverride) {
        if dst.material == nil, let m = src.material { dst.material = m }
        if dst.plateType == nil, let p = src.plateType { dst.plateType = p }
        if dst.gapOrSpec == nil, let g = src.gapOrSpec { dst.gapOrSpec = g }
        if dst.razorType == nil, let rt = src.razorType { dst.razorType = rt }
        if dst.isAdjustable != true, src.isAdjustable == true { dst.isAdjustable = true }
        if dst.isSlant != true, src.isSlant == true { dst.isSlant = true }
        if dst.bladeType == nil, let bt = src.bladeType { dst.bladeType = bt }
        if dst.handleBrand == nil, let hb = src.handleBrand { dst.handleBrand = hb }
        if dst.brushMaterial == nil, let bm = src.brushMaterial { dst.brushMaterial = bm }
        if dst.badgerTreatment == nil, let tr = src.badgerTreatment { dst.badgerTreatment = tr }
        if dst.badgerBand == nil, let bb = src.badgerBand { dst.badgerBand = bb }
        if dst.soapBase == nil, dst.soapBaseCleared != true {
            dst.soapBase = src.soapBase
            dst.soapBaseCleared = src.soapBaseCleared
        }
        if dst.scentNotes == nil, dst.scentNotesCleared != true {
            dst.scentNotes = src.scentNotes
            dst.scentNotesCleared = src.scentNotesCleared
        }
        if dst.ratings == nil { dst.ratings = src.ratings }
        dst.inheritProductAttributes(from: src.productAttributes)
        if dst.knotSize == nil, let ks = src.knotSize { dst.knotSize = ks }
        if dst.knotShape == nil, let sh = src.knotShape { dst.knotShape = sh }
        if dst.isSample != true, src.isSample == true { dst.isSample = true }
        if dst.status == nil, let st = src.status { dst.status = st }
        if dst.isManuallyConfirmed != true, src.isManuallyConfirmed == true {
            dst.isManuallyConfirmed = true
        }
    }

    private static func finalizeItems(
        from map: [GearIdentity: Agg],
        category: GearCategory
    ) -> [(identity: GearIdentity, item: GearItem)] {
        map.map { identity, agg in
            let keys = agg.rawKeys.sorted()
            let primaryKey = keys.first ?? "\(category.rawValue)|\(GearKnowledgeBase.normalizeKey(agg.override.name))"
            let normalizedStatus = GearStatus.normalized(agg.override.status, for: category)
            let item = GearItem(
                id: primaryKey,
                category: category,
                canonicalKey: primaryKey,
                brand: agg.brand,
                name: agg.override.name,
                model: agg.override.displayModel,
                count: agg.uses.count,
                lastUsedDate: agg.uses.first?.date ?? "",
                rawKeys: keys,
                isPending: agg.isPending,
                razorType: agg.override.razorType,
                isAdjustable: agg.override.isAdjustable ?? false,
                isSlant: agg.override.isSlant ?? false,
                material: agg.override.material,
                plateType: agg.override.plateType,
                gapOrSpec: agg.override.gapOrSpec,
                bladeType: agg.override.bladeType,
                handleBrand: agg.override.handleBrand,
                brushMaterial: agg.override.brushMaterial,
                badgerTreatment: agg.override.badgerTreatment,
                badgerBand: agg.override.badgerBand,
                soapBase: category == .soap ? agg.override.soapBase : nil,
                soapBaseCleared: category == .soap ? agg.override.soapBaseCleared : nil,
                scentNotes: category.supportsSample ? agg.override.scentNotes : nil,
                scentNotesCleared: category.supportsSample ? agg.override.scentNotesCleared : nil,
                ratings: agg.override.ratings,
                productAttributes: ScentTaxonomy.current(agg.override.productAttributes, notes: agg.override.scentNotes),
                knotSize: agg.override.knotSize,
                knotShape: agg.override.knotShape,
                isSample: agg.override.isSample ?? false,
                status: normalizedStatus,
                notes: agg.override.notes,
                recognizedSource: agg.override.recognizedSource,
                isManuallyConfirmed: agg.override.isManuallyConfirmed == true
            )
            return (identity, item)
        }
        .sorted { lhs, rhs in
            if lhs.item.count != rhs.item.count { return lhs.item.count > rhs.item.count }
            if lhs.item.lastUsedDate != rhs.item.lastUsedDate { return lhs.item.lastUsedDate > rhs.item.lastUsedDate }
            return lhs.item.id < rhs.item.id
        }
    }

    static func brandGroups(for items: [GearItem]) -> [BrandGroup] {
        let grouped = Dictionary(grouping: items, by: { $0.brand })
        return grouped.map { brand, list in
            let sorted = list.sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                return a.name < b.name
            }
            return BrandGroup(
                brand: brand,
                items: sorted,
                totalUses: sorted.reduce(0) { $0 + $1.count },
                latestDate: sorted.map(\.lastUsedDate).max() ?? ""
            )
        }
        .sorted { a, b in
            if a.totalUses != b.totalUses { return a.totalUses > b.totalUses }
            return a.brand < b.brand
        }
    }

    static func matchingItem(_ text: String, in items: [GearItem]) -> GearItem? {
        let name = GearKnowledgeBase.normalizeKey(text)
        guard !name.isEmpty else { return nil }
        let identities = items.filter { item in
            let key = "\(item.category.rawValue)|\(name)"
            return item.rawKeys.contains(key) || item.canonicalKey == key ||
                [item.name, item.canonicalDisplayName].contains { GearKnowledgeBase.normalizeKey($0) == name }
        }
        if !identities.isEmpty { return identities.count == 1 ? identities.first : nil }
        let models = items.filter { GearKnowledgeBase.normalizeKey($0.model) == name }
        return models.count == 1 ? models.first : nil
    }

    static func linkedSoap(key: String?, in soaps: [GearItem]) -> GearItem? {
        guard let key else { return nil }
        return soaps.first { $0.canonicalKey == key || $0.rawKeys.contains(key) }
    }

    static func matchingAftershaves(for soap: GearItem, in aftershaves: [GearItem]) -> [GearItem] {
        let keys = Set(soap.rawKeys + [soap.canonicalKey])
        let explicit = aftershaves.filter { $0.linkedSoapKey.map(keys.contains) == true }
        let brand = GearKnowledgeBase.normalizeKey(soap.brand)
        guard !brand.isEmpty, !["品牌未注明", "无品牌"].contains(brand) else { return explicit }

        func scentName(_ item: GearItem) -> String {
            let name = item.model.isEmpty ? item.name : item.model
            let normalized = GearKnowledgeBase.normalizeKey(name.replacingOccurrences(
                of: #"(?i)\b(?:after[\s-]*shave|shaving|soap|splash|balm|lotion|sample)\b|剃须皂|须后[水乳膏]?|小样"#,
                with: "", options: .regularExpression
            ))
            if normalized.hasPrefix(brand), normalized.count > brand.count {
                return String(normalized.dropFirst(brand.count))
            }
            return normalized
        }
        let name = scentName(soap)
        let inferred = aftershaves.filter {
            $0.linkedSoapKey == nil && !name.isEmpty && GearKnowledgeBase.normalizeKey($0.brand) == brand && scentName($0) == name
        }
        return explicit + inferred
    }

    static func searchCandidates(in all: [GearItem], query: String) -> [GearItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [GearItem]
        if q.isEmpty {
            filtered = all
        } else {
            filtered = all.filter { item in
                item.name.lowercased().contains(q) ||
                item.brand.lowercased().contains(q) ||
                item.model.lowercased().contains(q) ||
                item.canonicalDisplayName.lowercased().contains(q) ||
                item.rawKeys.contains(where: { $0.lowercased().contains(q) }) ||
                (item.handleBrand?.lowercased().contains(q) ?? false) ||
                (item.gapOrSpec?.lowercased().contains(q) ?? false) ||
                (item.material?.lowercased().contains(q) ?? false)
            }
        }
        return filtered.sorted { a, b in
            if a.status.searchPriority != b.status.searchPriority {
                return a.status.searchPriority < b.status.searchPriority
            }
            if a.count != b.count { return a.count > b.count }
            return a.lastUsedDate > b.lastUsedDate
        }
    }

    /// 双向判断剃须刀与刀片类型是否兼容（直剃与任何刀片均不兼容）
    static func isCompatible(razor: GearItem, blade: GearItem) -> Bool {
        guard let rType = razor.razorType else { return true }
        guard rType.requiresBlade else { return false }
        if let requiredBladeType = rType.matchingBladeType, let bType = blade.bladeType {
            return bType == requiredBladeType
        }
        return true
    }

    static func eligibleDrawItems(
        in all: [GearItem],
        category: GearCategory,
        matchingRazor razor: GearItem? = nil,
        matchingBlade blade: GearItem? = nil
    ) -> [GearItem] {
        if category == .blade {
            let inStock = all.filter { $0.status == .inStock }
            guard let razor = razor, let rType = razor.razorType else { return inStock }
            if !rType.requiresBlade { return [] }
            if let requiredBladeType = rType.matchingBladeType {
                return inStock.filter { $0.bladeType == requiredBladeType }
            }
            return inStock
        } else if category == .razor {
            let active = all.filter { $0.status == .active }
            guard let blade = blade else { return active }
            return active.filter { r in
                guard let rType = r.razorType else { return true }
                guard rType.requiresBlade else { return false }
                if let bType = blade.bladeType, let required = rType.matchingBladeType {
                    return required == bType
                }
                return true
            }
        } else {
            return all.filter { $0.status == .active }
        }
    }

    static func rawEntrySamples(forRawKey rawKey: String, category: GearCategory, in db: JournalDatabase) -> (display: String, count: Int) {
        var counts: [String: Int] = [:]
        for entry in db.entries {
            let values: [String]
            switch category {
            case .razor: values = entry.fieldValues(matching: ["剃须刀"])
            case .blade: values = entry.fieldValues(matching: ["刀片"]).map { GearKnowledgeBase.parseBladeUsage($0).baseName }
            case .brush: values = entry.fieldValues(matching: ["剃须刷"])
            case .soap: values = entry.fieldValues(matching: ["剃须皂"])
            case .preShave: values = entry.fieldValues(matching: ["须前"])
            case .afterShave: values = entry.fieldValues(matching: ["须后"])
            case .bowl:
                let b = entry.bowl
                values = b.isEmpty ? [] : [b]
            }
            for v in values {
                let k = "\(category.rawValue)|\(GearKnowledgeBase.normalizeKey(v))"
                if k == rawKey { counts[v, default: 0] += 1 }
            }
        }
        let total = counts.values.reduce(0, +)
        if let best = counts.max(by: { $0.value < $1.value })?.key {
            return (best, total)
        }
        let suffix = rawKey.split(separator: "|", maxSplits: 1).last.map(String.init) ?? rawKey
        return (suffix, 0)
    }

    static func isRazorAdjustable(_ razorText: String, in db: JournalDatabase) -> Bool {
        let trimmed = razorText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let (_, ov) = resolveGear(category: .razor, rawValue: trimmed, in: db)
        if let adj = ov.isAdjustable { return adj }
        let lower = trimmed.lowercased()
        return GearKnowledgeBase.knownAdjustableKeywords.contains(where: { lower.contains($0) })
    }

    static func suggestedNextUseCount(forBlade baseBladeName: String, in db: JournalDatabase) -> Int {
        let baseRaw = GearKnowledgeBase.parseBladeUsage(baseBladeName).baseName
        let targetNorm = GearKnowledgeBase.normalizeKey(baseRaw)
        guard !targetNorm.isEmpty else { return 1 }
        let (_, targetOv) = resolveGear(category: .blade, rawValue: baseRaw, in: db)
        let targetOvNameNorm = GearKnowledgeBase.normalizeKey(targetOv.name)
        let targetCanonicalNorm = GearKnowledgeBase.normalizeKey(targetOv.canonicalDisplayName)
        for entry in db.entries {
            for raw in entry.fieldValues(matching: ["刀片"]) {
                let parsed = GearKnowledgeBase.parseBladeUsage(raw)
                let (_, ov) = resolveGear(category: .blade, rawValue: raw, in: db)
                let entryBaseNorm = GearKnowledgeBase.normalizeKey(parsed.baseName)
                let entryOvNameNorm = GearKnowledgeBase.normalizeKey(ov.name)
                let entryCanonicalNorm = GearKnowledgeBase.normalizeKey(ov.canonicalDisplayName)
                if entryBaseNorm == targetNorm ||
                   entryOvNameNorm == targetNorm ||
                   entryOvNameNorm == targetOvNameNorm ||
                   entryCanonicalNorm == targetNorm ||
                   entryCanonicalNorm == targetCanonicalNorm {
                    return (parsed.useCount ?? 1) + 1
                }
            }
        }
        return 1
    }

    // MARK: - 器材引用检测与键工具

    static func removalKeys(for item: GearItem) -> Set<String> {
        var keys = Set(item.rawKeys)
        keys.insert(item.canonicalKey)
        let normKey = "\(item.category.rawValue)|\(GearKnowledgeBase.normalizeKey(item.name))"
        keys.insert(normKey)
        let canonicalDisplayKey = "\(item.category.rawValue)|\(GearKnowledgeBase.normalizeKey(item.canonicalDisplayName))"
        keys.insert(canonicalDisplayKey)
        return keys
    }

    static func fieldLabelPrefixes(for category: GearCategory) -> [String] {
        [category.rawValue]
    }

    static func labelMatchesCategory(_ label: String, prefixes: [String]) -> Bool {
        for prefix in prefixes {
            if label == prefix || (label.hasPrefix(prefix) && label.dropFirst(prefix.count).allSatisfy({ $0.isNumber })) {
                return true
            }
        }
        return false
    }

    static func normalizedKeyForFieldValue(_ rawValue: String, category: GearCategory) -> String? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "无", trimmed != "-" else { return nil }
        let effective: String
        switch category {
        case .blade:
            effective = GearKnowledgeBase.parseBladeUsage(trimmed).baseName
        case .bowl:
            effective = GearKnowledgeBase.extractBowlName(from: trimmed) ?? trimmed
        default:
            effective = trimmed
        }
        guard !effective.isEmpty else { return nil }
        return "\(category.rawValue)|\(GearKnowledgeBase.normalizeKey(effective))"
    }

    static func entryReferencesGear(_ entry: JournalEntry, category: GearCategory, targetKeys: Set<String>) -> Bool {
        let prefixes = fieldLabelPrefixes(for: category)
        for field in entry.fields {
            if labelMatchesCategory(field.label, prefixes: prefixes) {
                if let key = normalizedKeyForFieldValue(field.value, category: category),
                   targetKeys.contains(key) {
                    return true
                }
            } else if category == .bowl, field.label == "起泡" {
                let trimmed = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if let bowlName = GearKnowledgeBase.extractBowlName(from: trimmed) {
                    let key = "\(GearCategory.bowl.rawValue)|\(GearKnowledgeBase.normalizeKey(bowlName))"
                    if targetKeys.contains(key) {
                        return true
                    }
                }
            }
        }
        return false
    }

    static func referencedEntryCount(for item: GearItem, in db: JournalDatabase) -> Int {
        let keys = removalKeys(for: item)
        return db.entries.reduce(0) { partial, entry in
            if item.category == .brush {
                let referenced = setupFields(in: entry, database: db).contains { category, value in
                    guard category == .brush, let key = normalizedKeyForFieldValue(value, category: .brush) else { return false }
                    return keys.contains(key)
                }
                return partial + (referenced ? 1 : 0)
            }
            return partial + (entryReferencesGear(entry, category: item.category, targetKeys: keys) ? 1 : 0)
        }
    }

    // MARK: - 导出装备资料库（CSV）

    static func exportGearLibraryCSV(catalog: GearCatalogSnapshot) -> String {
        let headers = [
            "分类", "品牌", "手柄品牌", "型号", "完整名称", "使用次数", "最近使用",
            "状态", "小样", "待确认", "刀型", "可调刀", "Slant斜头", "剃须刀材质", "底板形制",
            "刀隙/版本", "刀片类型", "刷毛材质", "獾毛处理", "獾毛段数", "结径", "毛型", "备注", "皂基", "香调"
        ]
        var lines: [String] = [headers.map(csvEscape).joined(separator: ",")]
        for cat in GearCategory.allCases {
            for item in catalog.items(for: cat) {
                let row: [String] = [
                    cat.rawValue,
                    item.brand,
                    item.handleBrand ?? "",
                    item.model,
                    item.name,
                    "\(item.count)",
                    item.lastUsedDate,
                    item.status.rawValue,
                    item.isSample ? "是" : "",
                    item.isPending ? "待确认" : "",
                    item.razorType?.rawValue ?? "",
                    item.isAdjustable ? "是" : "",
                    item.isSlant ? "是" : "",
                    item.material ?? "",
                    item.plateType?.rawValue ?? "",
                    item.gapOrSpec ?? "",
                    item.bladeType?.rawValue ?? "",
                    item.brushMaterial?.rawValue ?? "",
                    item.badgerTreatment?.rawValue ?? "",
                    item.badgerBand?.rawValue ?? "",
                    item.knotSize ?? "",
                    item.knotShape?.rawValue ?? "",
                    item.notes ?? "",
                    item.soapBase ?? "",
                    item.scentNotes ?? ""
                ]
                lines.append(row.map(csvEscape).joined(separator: ","))
            }
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n")
    }

    private static func csvEscape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") || field.contains("\r") {
            return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return field
    }
}
