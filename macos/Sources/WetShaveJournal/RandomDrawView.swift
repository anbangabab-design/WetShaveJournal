import SwiftUI

// MARK: - 同牌 / 同香须后匹配引擎（严格排除心愿单与泛香调词误命中）

enum AftershaveMatchTier: Int, Equatable, Comparable {
    case exactLineOrScent = 3
    case sameBrand = 2
    case randomFallback = 1

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var badgeText: String? {
        switch self {
        case .exactLineOrScent: return L10n.t("同款/同香匹配", "Scent Matched")
        case .sameBrand: return L10n.t("同品牌匹配", "Brand Matched")
        case .randomFallback: return nil
        }
    }
}

struct AftershaveMatchSelection: Equatable {
    let item: GearItem
    let tier: AftershaveMatchTier
}

enum AftershaveScentMatcher {
    private static let genericBrands: Set<String> = [
        "品牌未注明", "无品牌", "仿刀", "unknown", "unknown brand", "clone"
    ]

    /// 泛香调词表：仅凭这些宽泛单调词巧合重合时，绝不误判为「明确同香」
    private static let genericScentTokens: Set<String> = [
        // English broad notes & families
        "citrus", "wood", "woods", "woody", "floral", "flower", "fresh", "sweet", "spicy", "spice",
        "musk", "amber", "vanilla", "cedar", "cedarwood", "sandalwood", "bergamot", "lemon", "orange",
        "lime", "grapefruit", "mint", "menthol", "green", "herbal", "herb", "earthy", "earth",
        "leather", "tobacco", "smoke", "smoky", "aquatic", "marine", "powdery", "clean", "warm",
        "cool", "dry", "soft", "light", "dark", "rich", "soap", "soapy", "fruity", "fruit",
        "notes", "note", "scent", "fragrance", "blend", "accord", "top", "heart", "middle", "base",
        "oakmoss", "lavender", "patchouli", "vetiver", "pine", "rose", "jasmine",
        // Chinese broad notes & families
        "木质", "木香", "木调", "柑橘", "柑橘调", "花香", "花果", "花调", "清新", "清凉", "薄荷",
        "麝香", "琥珀", "香草", "雪松", "檀香", "佛手柑", "香柠檬", "柠檬", "甜橙", "青柠", "葡萄柚",
        "辛辣", "辛香", "草本", "草香", "绿叶", "泥土", "皮革", "烟草", "烟熏", "海洋", "水生",
        "粉感", "温暖", "皂香", "淡香", "浓香", "东方调", "果香", "橡苔", "薰衣草", "广藿香", "岩兰草",
        "松木", "玫瑰", "茉莉", "前调", "中调", "后调", "尾调", "香调"
    ]

    private static let genericLineStems: Set<String> = [
        "classic", "original", "regular", "standard", "special", "signature", "no1", "no.1",
        "fresh", "wood", "citrus", "mint", "lavender", "sandalwood", "经典", "原味", "标准"
    ]

    private static let productFormSuffixes: [String] = [
        "aftershave splash", "aftershave balm", "aftershave lotion", "aftershave tonic",
        "after shave splash", "after shave balm", "after shave lotion", "after shave",
        "shaving soap", "shave soap", "shaving cream", "shave cream",
        "savon a raser", "savon à raser", "savon",
        "aftershave", "splash", "balm", "lotion", "tonic", "elixir", "cologne", "edp", "edt",
        "soap", "cream", "croap", "sample", "as",
        "剃须皂", "须皂", "剃须膏", "须后水", "须后乳", "须后膏", "须后", "爽肤水", "小样"
    ]

    static func normalizedBrand(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !genericBrands.contains(trimmed) else { return "" }
        return GearKnowledgeBase.normalizeKey(trimmed)
    }

    static func normalizedLineStem(brand: String, model: String, name: String) -> String {
        var text = (model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? name : model)
            .lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)
        let cleanBrand = brand.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)
        if !cleanBrand.isEmpty, !genericBrands.contains(cleanBrand), text.hasPrefix(cleanBrand) {
            text = String(text.dropFirst(cleanBrand.count))
        }
        // 剥离常见括号规格/小样后缀
        text = text.replacingOccurrences(of: #"\([^)]*\)|（[^）]*）"#, with: " ", options: .regularExpression)
        for suffix in productFormSuffixes {
            let escaped = NSRegularExpression.escapedPattern(for: suffix)
            text = text.replacingOccurrences(of: #"(?<=^|[\s\-·_/])"# + escaped + #"(?=$|[\s\-·_/])"#, with: " ", options: .regularExpression)
            if text.hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count))
            }
        }
        return GearKnowledgeBase.normalizeKey(text)
    }

    static func normalizedScentTokens(from raw: String?) -> [String] {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let folded = trimmed
            .lowercased()
            .folding(options: .diacriticInsensitive, locale: .current)
        // 去掉「前调: / Top: / 中调: / Heart: / 后调: / Base:」引导标签
        let withoutPrefixes = folded.replacingOccurrences(
            of: #"(?:top|heart|middle|base|notes?|前调|中调|后调|尾调|香调)\s*[:：]\s*"#,
            with: "",
            options: .regularExpression
        )
        let separators = CharacterSet(charactersIn: ",，、/·;；+&|\n\r")
        let parts = withoutPrefixes.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        var seen = Set<String>()
        var result: [String] = []
        for part in parts where seen.insert(part).inserted {
            result.append(part)
        }
        return result
    }

    static func matchTier(soap: GearItem, aftershave: GearItem) -> AftershaveMatchTier {
        guard aftershave.status == .active else { return .randomFallback }

        let soapBrand = normalizedBrand(soap.brand)
        let asBrand = normalizedBrand(aftershave.brand)
        let isSameBrand = !soapBrand.isEmpty && soapBrand == asBrand

        // 1A. 同款产品线匹配（剥离 Soap/Splash/Balm 等品类后缀后型号一致）
        let soapStem = normalizedLineStem(brand: soap.brand, model: soap.model, name: soap.name)
        let asStem = normalizedLineStem(brand: aftershave.brand, model: aftershave.model, name: aftershave.name)
        if !soapStem.isEmpty && soapStem == asStem {
            if isSameBrand && soapStem.count >= 2 {
                return .exactLineOrScent
            }
            if !isSameBrand && soapStem.count >= 4 && !genericLineStems.contains(soapStem) && !genericScentTokens.contains(soapStem) {
                return .exactLineOrScent
            }
        }

        // 1B. 规范化后明确同香匹配（严防仅凭单个泛香调词巧合命中）
        let soapTokens = Set(normalizedScentTokens(from: soap.scentNotes))
        let asTokens = Set(normalizedScentTokens(from: aftershave.scentNotes))
        if !soapTokens.isEmpty && !asTokens.isEmpty {
            let shared = soapTokens.intersection(asTokens)
            let distinctiveShared = shared.filter { !genericScentTokens.contains($0) }
            let unionCount = soapTokens.union(asTokens).count
            let jaccard = unionCount > 0 ? Double(shared.count) / Double(unionCount) : 0

            if soapTokens == asTokens {
                // 若双方仅写了同一个泛香调词（如都只写「木质」或「citrus」），拒绝误判为明确同香
                if soapTokens.count >= 2 || !distinctiveShared.isEmpty {
                    return .exactLineOrScent
                }
            }
            if distinctiveShared.count >= 2 {
                return .exactLineOrScent
            }
            if shared.count >= 2 && jaccard >= 0.5 && (!distinctiveShared.isEmpty || shared.count >= 3 || isSameBrand) {
                return .exactLineOrScent
            }
            if isSameBrand && !distinctiveShared.isEmpty {
                return .exactLineOrScent
            }
        }

        // 2. 同品牌回退
        if isSameBrand {
            return .sameBrand
        }

        // 3. 常规随机
        return .randomFallback
    }

    /// 返回最高命中层级的候选池（严格排除非 `.active` 如 `wishlist` 心愿单）
    static func prioritizedPool(
        for soap: GearItem,
        from candidates: [GearItem]
    ) -> (tier: AftershaveMatchTier, items: [GearItem]) {
        let activeOnly = candidates.filter { $0.status == .active }
        guard !activeOnly.isEmpty else { return (.randomFallback, []) }

        let exact = activeOnly.filter { matchTier(soap: soap, aftershave: $0) == .exactLineOrScent }
        if !exact.isEmpty { return (.exactLineOrScent, exact) }

        let sameBrand = activeOnly.filter { matchTier(soap: soap, aftershave: $0) == .sameBrand }
        if !sameBrand.isEmpty { return (.sameBrand, sameBrand) }

        return (.randomFallback, activeOnly)
    }

    static func pickCandidate(
        for soap: GearItem,
        from candidates: [GearItem],
        excludingID: String? = nil,
        picker: ([GearItem]) -> GearItem? = { $0.randomElement() }
    ) -> AftershaveMatchSelection? {
        let (tier, pool) = prioritizedPool(for: soap, from: candidates)
        guard !pool.isEmpty else { return nil }
        let effective = (pool.count > 1 && excludingID != nil)
            ? pool.filter { $0.id != excludingID }
            : pool
        guard let chosen = picker(effective.isEmpty ? pool : effective) else { return nil }
        return AftershaveMatchSelection(item: chosen, tier: tier)
    }

    /// 纯函数整套抽签辅助（便于 UI 与单测共用完全一致的「先定皂再配须后 + 锁定保护」规则）
    static func rollFullSetup(
        enabledCategories: Set<GearCategory>,
        lockedCategories: Set<GearCategory>,
        currentDrawn: [GearCategory: GearItem],
        preferMatchingAftershave: Bool,
        poolProvider: (GearCategory, [GearCategory: GearItem]) -> [GearItem],
        picker: ([GearItem]) -> GearItem? = { $0.randomElement() }
    ) -> [GearCategory: GearItem] {
        var next = currentDrawn

        // 严格顺序：先剃须刀、再刀片、再剃须皂，最后处理其余品类（确保先定皂再抽须后）
        let ordered: [GearCategory] = [.razor, .blade, .soap, .brush, .preShave, .afterShave, .bowl]

        for cat in ordered {
            guard enabledCategories.contains(cat), !lockedCategories.contains(cat) else { continue }
            let pool = poolProvider(cat, next)
            if pool.isEmpty {
                next.removeValue(forKey: cat)
                continue
            }
            if cat == .afterShave,
               preferMatchingAftershave,
               enabledCategories.contains(.soap),
               let activeSoap = next[.soap] {
                if let picked = pickCandidate(for: activeSoap, from: pool, excludingID: nil, picker: picker) {
                    next[.afterShave] = picked.item
                }
            } else {
                let currentID = next[cat]?.id
                let candidates = (pool.count > 1 && currentID != nil) ? pool.filter { $0.id != currentID } : pool
                next[cat] = picker(candidates)
            }
        }
        return next
    }

    /// 单独重抽或改选剃须皂后，仅联动已启用且未锁定的须后槽
    static func syncAftershaveAfterSoapChange(
        soap: GearItem?,
        enabledCategories: Set<GearCategory>,
        lockedCategories: Set<GearCategory>,
        preferMatchingAftershave: Bool,
        currentAftershave: GearItem?,
        aftershavePool: [GearItem],
        picker: ([GearItem]) -> GearItem? = { $0.randomElement() }
    ) -> GearItem? {
        guard preferMatchingAftershave,
              enabledCategories.contains(.afterShave),
              !lockedCategories.contains(.afterShave),
              let soap else {
            return currentAftershave
        }
        return pickCandidate(for: soap, from: aftershavePool, excludingID: nil, picker: picker)?.item
    }
}

struct RandomDrawView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    @Binding var seedRequest: SetupSeedRequest?
    let onRecordSOTD: (SOTDDraft) -> Void

    // 统一配装工作台状态（随机抽签与 AI 推荐共用同一套槽位、品类与锁定状态）
    @State private var enabledCategories: Set<GearCategory> = Set(GearCategory.allCases)
    @State private var lockedCategories: Set<GearCategory> = []
    @State private var drawnItems: [GearCategory: GearItem] = [:]
    @State private var preferMatchingAftershave: Bool = true

    // AI 智能配装顾问状态
    @State private var advisorPrompt: String = ""
    @State private var isRecommending: Bool = false
    @State private var advisorError: String? = nil
    @State private var advisorReason: String = ""
    @State private var isAIAdjustedManually: Bool = false
    @State private var advisorRequestToken: UUID = UUID()
    @State private var advisorTask: Task<Void, Never>? = nil

    private var activeRazor: GearItem? {
        enabledCategories.contains(.razor) ? drawnItems[.razor] : nil
    }

    private var activeBlade: GearItem? {
        enabledCategories.contains(.blade) ? drawnItems[.blade] : nil
    }

    private var lockedRazor: GearItem? {
        (enabledCategories.contains(.razor) && lockedCategories.contains(.razor)) ? drawnItems[.razor] : nil
    }

    private var lockedBlade: GearItem? {
        (enabledCategories.contains(.blade) && lockedCategories.contains(.blade)) ? drawnItems[.blade] : nil
    }

    /// 双向锁定冲突检测：若用户同时锁定了不兼容的剃须刀与刀片，保留用户选择并明示冲突
    private var lockConflictMessage: String? {
        guard let r = lockedRazor, let b = lockedBlade else { return nil }
        guard !GearCatalogService.isCompatible(razor: r, blade: b) else { return nil }
        if let rt = r.razorType, !rt.requiresBlade {
            return L10n.t(
                "已锁定的「\(r.model)」为直剃（无需刀片），与已锁定的刀片「\(b.model)」冲突；已保留你的选择，解锁其中一项即可恢复自动匹配。",
                "Locked straight razor \"\(r.model)\" needs no blade and conflicts with locked blade \"\(b.model)\". Unlock either slot to resume matching."
            )
        }
        let need = r.razorType?.matchingBladeType?.displayName ?? ""
        let got = b.bladeType?.displayName ?? ""
        return L10n.t(
            "已锁定的剃须刀「\(r.model)」需要 \(need) 刀片，与已锁定的「\(b.model)」(\(got)) 冲突；已保留你的选择，解锁其中一项即可恢复自动匹配。",
            "Locked razor \"\(r.model)\" requires \(need) blades, conflicting with locked \"\(b.model)\" (\(got)). Unlock either slot to resume matching."
        )
    }

    private var hasAnySelectedItem: Bool {
        enabledCategories.contains { drawnItems[$0] != nil }
    }

    private var unlockedEnabledCount: Int {
        enabledCategories.filter { !lockedCategories.contains($0) }.count
    }

    private var quickAdvisorPrompts: [(zh: String, en: String)] {
        [
            ("两天硬茬，要温和无痛 BBS", "2-day stubble, gentle painless BBS"),
            ("消灭长期吃灰的冷门器材", "Dust off neglected gear I rarely use"),
            ("清爽提神的搭配体验", "Fresh, crisp and uplifting shave"),
            ("经典高舒适度黄金组合", "Proven ultra-comfortable golden combo")
        ]
    }

    private func eligiblePool(for cat: GearCategory) -> [GearItem] {
        if cat == .blade {
            let razorRef = lockedRazor ?? activeRazor
            return store.eligibleDrawItems(for: .blade, matchingRazor: razorRef)
        }
        if cat == .razor {
            return store.eligibleDrawItems(for: .razor, matchingBlade: lockedBlade)
        }
        return store.eligibleDrawItems(for: cat)
    }

    @ViewBuilder
    private var headerActionButtons: some View {
        HStack(spacing: 10) {
            if !lockedCategories.isEmpty {
                Button {
                    invalidatePendingAI()
                    lockedCategories.removeAll()
                } label: {
                    Label(L10n.t("全部解锁", "Unlock All"), systemImage: "lock.open")
                        .font(.system(size: 14, weight: .medium))
                }
                .buttonStyle(.bordered)
                .fixedSize()
            }

            Button {
                drawAll()
            } label: {
                Label(L10n.t("随机抽全套", "Roll All"), systemImage: "dice.fill")
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(ShaveTheme.accent)
            .controlSize(.large)
            .fixedSize()
            .disabled(enabledCategories.isEmpty || unlockedEnabledCount == 0)

            Button {
                onRecordSOTD(buildDraft())
            } label: {
                Label(L10n.t("用这套记 SOTD", "Log This Setup"), systemImage: "square.and.pencil")
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .fixedSize()
            .disabled(!hasAnySelectedItem || store.isReadOnlyProtected)
        }
    }

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // 顶栏（自适应窄屏换行，按钮绝不截断）
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 14) {
                        Text(L10n.t("今日配装", "Today's Setup"))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .lineLimit(1)
                        Spacer(minLength: 10)
                        headerActionButtons
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.t("今日配装", "Today's Setup"))
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                        headerActionButtons
                    }
                }

                // 统一控制卡片：共享参与品类 + AI 智能配装输入栏
                SectionCard {
                    VStack(alignment: .leading, spacing: 16) {
                        // 1. 参与品类（随机抽签与 AI 推荐共同遵守）
                        VStack(alignment: .leading, spacing: 11) {
                            HStack(spacing: 12) {
                                Text(L10n.t("参与品类", "Categories"))
                                    .font(.system(size: 15.5, weight: .semibold))
                                Text(L10n.t("随机抽签与 AI 推荐共用", "Shared by Random & AI"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(L10n.t("全选", "All")) {
                                    applyCategories(Set(GearCategory.allCases))
                                }
                                .font(.system(size: 13.5, weight: .medium))
                                .buttonStyle(.link)
                                Button(L10n.t("核心四件", "Core Four")) {
                                    applyCategories([.razor, .blade, .brush, .soap])
                                }
                                .font(.system(size: 13.5, weight: .medium))
                                .buttonStyle(.link)
                            }

                            FlowLayout(spacing: 8, lineSpacing: 8) {
                                ForEach(GearCategory.allCases) { cat in
                                    let isIncluded = enabledCategories.contains(cat)
                                    let poolCount = eligiblePool(for: cat).count

                                    Button {
                                        toggleCategory(cat)
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 14))
                                            Text(cat.displayName)
                                                .font(.system(size: 14, weight: isIncluded ? .semibold : .medium))
                                            Text("\(poolCount)")
                                                .font(.system(size: 12.5, design: .monospaced))
                                                .foregroundStyle(isIncluded ? ShaveTheme.accent.opacity(0.85) : .secondary)
                                        }
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 7)
                                        .background(
                                            Capsule().fill(isIncluded ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme))
                                        )
                                        .overlay(
                                            Capsule().stroke(isIncluded ? ShaveTheme.accent.opacity(0.38) : Color.clear, lineWidth: 1)
                                        )
                                        .foregroundStyle(isIncluded ? ShaveTheme.accent : .secondary)
                                        .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            Toggle(
                                L10n.t("优先匹配同牌 / 同香须后（仅从在用须后匹配，不含心愿单）", "Prefer matching brand/scent aftershave (active only, excludes wishlist)"),
                                isOn: $preferMatchingAftershave
                            )
                            .toggleStyle(.checkbox)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .disabled(!enabledCategories.contains(.soap) || !enabledCategories.contains(.afterShave))
                        }

                        Divider()

                        // 2. AI 智能配装栏（严格围绕已勾选品类与已锁定装备配齐其余槽位）
                        VStack(alignment: .leading, spacing: 11) {
                            HStack(spacing: 8) {
                                Label(L10n.t("AI 智能配装", "AI Setup Advisor"), systemImage: "sparkles")
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundStyle(ShaveTheme.accent)
                                if !lockedCategories.isEmpty {
                                    TagPill(
                                        text: L10n.t("围绕已锁定的 \(lockedCategories.count) 件配齐", "Building around \(lockedCategories.count) locked"),
                                        color: ShaveTheme.accent
                                    )
                                }
                                Spacer()
                            }

                            if !store.aiConfig.isReady {
                                Text(L10n.t(
                                    "在「外观与设置 → AI 识别接口」配置 API Key 后，即可在此一键让 AI 按参与品类与锁定装备智能配装。",
                                    "Configure your AI API key in Settings to generate smart setups respecting your selected categories and locked gear."
                                ))
                                .font(.system(size: 13.5))
                                .foregroundStyle(.secondary)
                            } else {
                                HStack(spacing: 10) {
                                    TextField(
                                        L10n.t("输入今日诉求，如：两天硬茬温和无痛 / 消灭吃灰 / 清爽提神...", "Describe today's goal, e.g., gentle BBS / dust off unused gear..."),
                                        text: $advisorPrompt
                                    )
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 14.5))
                                    .onSubmit {
                                        triggerAIAdvisorIfPossible()
                                    }

                                    Button {
                                        triggerAIAdvisorIfPossible()
                                    } label: {
                                        HStack(spacing: 6) {
                                            if isRecommending { ProgressView().controlSize(.small) }
                                            Label(
                                                isRecommending ? L10n.t("配装中...", "Thinking...") : L10n.t("AI 推荐", "AI Pick"),
                                                systemImage: "sparkles"
                                            )
                                            .font(.system(size: 14, weight: .semibold))
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(ShaveTheme.accent)
                                    .fixedSize()
                                    .disabled(
                                        isRecommending
                                            || enabledCategories.isEmpty
                                            || unlockedEnabledCount == 0
                                            || advisorPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    )
                                }

                                FlowLayout(spacing: 8, lineSpacing: 8) {
                                    ForEach(quickAdvisorPrompts, id: \.zh) { chip in
                                        let text = L10n.t(chip.zh, chip.en)
                                        Button {
                                            advisorPrompt = text
                                            triggerAIAdvisorIfPossible()
                                        } label: {
                                            Text(text)
                                                .font(.system(size: 13.5, weight: .medium))
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6.5)
                                                .background(Capsule().fill(ShaveTheme.subtleSurface(scheme)))
                                                .foregroundStyle(.primary)
                                                .contentShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isRecommending || enabledCategories.isEmpty || unlockedEnabledCount == 0)
                                    }
                                }

                                if unlockedEnabledCount == 0 && !enabledCategories.isEmpty {
                                    Text(L10n.t("所有启用品类均已锁定；解锁至少一个品类即可重新抽签或让 AI 配装。", "All enabled categories are locked. Unlock at least one slot to roll or ask AI."))
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                }

                                if let err = advisorError {
                                    Text(err)
                                        .font(.system(size: 13.5))
                                        .foregroundStyle(ShaveTheme.crimson)
                                }
                            }
                        }
                    }
                }

                // 双向锁定冲突提示条（保留用户选择，明示不兼容原因）
                if let conflict = lockConflictMessage {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(ShaveTheme.amber)
                            .padding(.top, 1)
                        Text(conflict)
                            .font(.system(size: 14))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ShaveTheme.amber.opacity(0.12)))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(ShaveTheme.amber.opacity(0.45), lineWidth: 1))
                }

                // AI 搭配理由卡片（单抽微调后保留理由并标注「已手动微调」）
                if !advisorReason.isEmpty {
                    SectionCard {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 16))
                                .foregroundStyle(ShaveTheme.accent)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text(L10n.t("AI 搭配理由", "Why This Setup"))
                                        .font(.system(size: 15.5, weight: .semibold))
                                    if isAIAdjustedManually {
                                        TagPill(text: L10n.t("已手动微调", "Manually Adjusted"), neutral: true)
                                    }
                                    Spacer()
                                    Button {
                                        advisorReason = ""
                                        isAIAdjustedManually = false
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(4)
                                    }
                                    .buttonStyle(.plain)
                                }
                                Text(advisorReason)
                                    .font(.system(size: 15))
                                    .lineSpacing(4)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }

                // 统一装备槽位网格（所有槽位均支持锁定与单抽微调）
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 310, maximum: 460), spacing: 16)],
                    spacing: 16
                ) {
                    ForEach(GearCategory.allCases) { cat in
                        if enabledCategories.contains(cat) {
                            DrawSlotCard(
                                category: cat,
                                item: drawnItems[cat],
                                isLocked: lockedCategories.contains(cat),
                                matchingRazor: cat == .blade ? (lockedRazor ?? activeRazor) : nil,
                                matchingBlade: cat == .razor ? lockedBlade : nil,
                                matchingSoap: (cat == .afterShave && preferMatchingAftershave && enabledCategories.contains(.soap)) ? drawnItems[.soap] : nil,
                                choices: eligiblePool(for: cat),
                                onSelect: { item in
                                    invalidatePendingAI()
                                    drawnItems[cat] = item
                                    syncPartner(after: cat)
                                    if !advisorReason.isEmpty { isAIAdjustedManually = true }
                                },
                                onToggleLock: { toggleLock(cat) },
                                onRollSingle: { drawSingle(cat) }
                            )
                        }
                    }
                }
            }
            .padding(26)
        }
        .onChange(of: seedRequest, initial: true) { _, request in
            guard let request else { return }
            applySeedRequest(request)
            seedRequest = nil
        }
        .onDisappear {
            advisorTask?.cancel()
            advisorTask = nil
        }
    }

    // MARK: - 状态变更与防晚到覆盖保护

    private func invalidatePendingAI() {
        advisorRequestToken = UUID()
        advisorTask?.cancel()
        advisorTask = nil
        isRecommending = false
    }

    private func applyCategories(_ next: Set<GearCategory>) {
        invalidatePendingAI()
        enabledCategories = next
        let disabled = Set(GearCategory.allCases).subtracting(next)
        for cat in disabled {
            drawnItems.removeValue(forKey: cat)
            lockedCategories.remove(cat)
        }
        if !advisorReason.isEmpty {
            isAIAdjustedManually = true
        }
    }

    private func toggleCategory(_ cat: GearCategory) {
        var next = enabledCategories
        if next.contains(cat) {
            next.remove(cat)
        } else {
            next.insert(cat)
        }
        applyCategories(next)
    }

    private func toggleLock(_ category: GearCategory) {
        invalidatePendingAI()
        if lockedCategories.contains(category) {
            lockedCategories.remove(category)
        } else if drawnItems[category] != nil {
            lockedCategories.insert(category)
        }
    }

    private func triggerAIAdvisorIfPossible() {
        let req = advisorPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !req.isEmpty, !isRecommending, !enabledCategories.isEmpty, unlockedEnabledCount > 0 else { return }
        advisorTask?.cancel()
        advisorTask = Task {
            await runAIAdvisor(requirement: req)
        }
    }

    private func runAIAdvisor(requirement: String) async {
        let token = UUID()
        advisorRequestToken = token
        let snapshotEnabled = enabledCategories
        let snapshotLocked = lockedCategories
        let snapshotLockedItems: [GearCategory: GearItem] = Dictionary(
            uniqueKeysWithValues: snapshotLocked.compactMap { cat in
                guard snapshotEnabled.contains(cat), let item = drawnItems[cat] else { return nil }
                return (cat, item)
            }
        )

        isRecommending = true
        advisorError = nil
        defer {
            if advisorRequestToken == token {
                isRecommending = false
            }
        }

        var eligible: [GearCategory: [GearItem]] = [:]
        for cat in GearCategory.allCases where snapshotEnabled.contains(cat) {
            eligible[cat] = eligiblePool(for: cat)
        }

        do {
            let rec = try await WebGearRecognizer.shared.recommendSetup(
                requirement: requirement,
                enabledCategories: snapshotEnabled,
                lockedItems: snapshotLockedItems,
                eligibleByCategory: eligible,
                comboStats: store.razorBladeComboStats(),
                aiConfig: store.aiConfig
            )

            // 严格丢弃已过期请求的结果，防止晚到结果覆盖用户在等待期间的手动修改
            guard !Task.isCancelled,
                  advisorRequestToken == token,
                  enabledCategories == snapshotEnabled,
                  lockedCategories == snapshotLocked else {
                return
            }

            for cat in GearCategory.allCases where snapshotEnabled.contains(cat) {
                guard !snapshotLocked.contains(cat) else { continue }
                if let picked = rec.selectedItems[cat] {
                    drawnItems[cat] = picked
                } else if cat == .blade, let r = drawnItems[.razor], r.razorType?.requiresBlade == false {
                    drawnItems.removeValue(forKey: .blade)
                }
            }
            advisorReason = rec.reason
            isAIAdjustedManually = false
        } catch {
            guard !Task.isCancelled, advisorRequestToken == token else { return }
            advisorError = error.localizedDescription
        }
    }

    private func drawAll() {
        invalidatePendingAI()
        advisorReason = ""
        isAIAdjustedManually = false
        advisorError = nil

        drawnItems = AftershaveScentMatcher.rollFullSetup(
            enabledCategories: enabledCategories,
            lockedCategories: lockedCategories,
            currentDrawn: drawnItems,
            preferMatchingAftershave: preferMatchingAftershave,
            poolProvider: { cat, draft in
                if cat == .blade {
                    let razorRef = (enabledCategories.contains(.razor) && lockedCategories.contains(.razor))
                        ? draft[.razor]
                        : (enabledCategories.contains(.razor) ? draft[.razor] : nil)
                    return store.eligibleDrawItems(for: .blade, matchingRazor: razorRef)
                }
                if cat == .razor {
                    return store.eligibleDrawItems(for: .razor, matchingBlade: lockedBlade)
                }
                return store.eligibleDrawItems(for: cat)
            }
        )
        for cat in GearCategory.allCases where drawnItems[cat] == nil {
            lockedCategories.remove(cat)
        }
    }

    private func drawSingle(_ category: GearCategory) {
        invalidatePendingAI()
        drawSingleInternal(category, autoSyncPartner: true)
        if !advisorReason.isEmpty {
            isAIAdjustedManually = true
        }
    }

    private func drawSingleInternal(_ category: GearCategory, autoSyncPartner: Bool) {
        let pool = eligiblePool(for: category)
        if pool.isEmpty {
            drawnItems.removeValue(forKey: category)
            lockedCategories.remove(category)
        } else if category == .afterShave,
                  preferMatchingAftershave,
                  enabledCategories.contains(.soap),
                  let activeSoap = drawnItems[.soap] {
            let currentID = drawnItems[.afterShave]?.id
            if let picked = AftershaveScentMatcher.pickCandidate(for: activeSoap, from: pool, excludingID: currentID) {
                drawnItems[.afterShave] = picked.item
            }
        } else {
            let currentID = drawnItems[category]?.id
            let candidates = (pool.count > 1 && currentID != nil)
                ? pool.filter { $0.id != currentID }
                : pool
            drawnItems[category] = candidates.randomElement()
        }

        if autoSyncPartner { syncPartner(after: category) }
    }

    private func syncPartner(after category: GearCategory) {
        // 抽剃须刀后，若刀片启用且未锁定，自动同步兼容刀片
        if category == .razor && enabledCategories.contains(.blade) && !lockedCategories.contains(.blade) {
            let newRazor = drawnItems[.razor]
            if let rType = newRazor?.razorType, !rType.requiresBlade {
                drawnItems.removeValue(forKey: .blade)
            } else if let r = newRazor,
                      let currentBlade = drawnItems[.blade],
                      !GearCatalogService.isCompatible(razor: r, blade: currentBlade) {
                drawSingleInternal(.blade, autoSyncPartner: false)
            } else if newRazor != nil, drawnItems[.blade] == nil {
                drawSingleInternal(.blade, autoSyncPartner: false)
            }
        }

        // 抽刀片后，若剃须刀启用且未锁定且不兼容，自动重抽一把兼容剃须刀
        if category == .blade && enabledCategories.contains(.razor) && !lockedCategories.contains(.razor),
           let newBlade = drawnItems[.blade],
           let currentRazor = drawnItems[.razor],
           !GearCatalogService.isCompatible(razor: currentRazor, blade: newBlade) {
            let compatRazors = store.eligibleDrawItems(for: .razor, matchingBlade: newBlade)
            drawnItems[.razor] = compatRazors.randomElement()
        }

        // 单独重抽或改选剃须皂后，仅联动已启用且未锁定的须后槽（开启同牌/同香匹配时）
        if category == .soap {
            let synced = AftershaveScentMatcher.syncAftershaveAfterSoapChange(
                soap: drawnItems[.soap],
                enabledCategories: enabledCategories,
                lockedCategories: lockedCategories,
                preferMatchingAftershave: preferMatchingAftershave,
                currentAftershave: drawnItems[.afterShave],
                aftershavePool: eligiblePool(for: .afterShave)
            )
            if let synced {
                drawnItems[.afterShave] = synced
            } else if preferMatchingAftershave && enabledCategories.contains(.afterShave) && !lockedCategories.contains(.afterShave) && eligiblePool(for: .afterShave).isEmpty {
                drawnItems.removeValue(forKey: .afterShave)
            }
        }
    }

    /// 从统计页「刀+刀片搭配」带入并锁定：按规范 GearIdentity 定位并核对在用/在库状态
    private func applySeedRequest(_ request: SetupSeedRequest) {
        invalidatePendingAI()
        advisorReason = ""
        isAIAdjustedManually = false
        advisorError = nil

        let eligibleRazors = store.eligibleDrawItems(for: .razor)
        let eligibleBlades = store.eligibleDrawItems(for: .blade)
        let razorItem = eligibleRazors.first { GearIdentity(item: $0) == request.razorIdentity }
        let bladeItem = eligibleBlades.first { GearIdentity(item: $0) == request.bladeIdentity }

        var missingParts: [String] = []
        if let r = razorItem {
            enabledCategories.insert(.razor)
            drawnItems[.razor] = r
            lockedCategories.insert(.razor)
        } else {
            missingParts.append(L10n.t("剃须刀（非在用状态或已移除）", "razor (not active)"))
        }

        if let b = bladeItem {
            enabledCategories.insert(.blade)
            drawnItems[.blade] = b
            lockedCategories.insert(.blade)
        } else {
            missingParts.append(L10n.t("刀片（非在库状态或已移除）", "blade (not in stock)"))
        }

        if missingParts.isEmpty {
            store.showToast(L10n.t("已锁定搭配「\(request.displayTitle)」，可直接抽签或让 AI 配齐其余装备", "Locked \"\(request.displayTitle)\" — roll or ask AI to complete the rest"))
        } else {
            store.showToast(L10n.t(
                "未能完整带入：\(missingParts.joined(separator: "、"))",
                "Could not lock: \(missingParts.joined(separator: ", "))"
            ))
        }
    }

    private func buildDraft() -> SOTDDraft {
        SOTDDraft(
            razor: enabledCategories.contains(.razor) ? (drawnItems[.razor]?.name ?? "") : "",
            blade: enabledCategories.contains(.blade) ? (drawnItems[.blade]?.name ?? "") : "",
            brush: enabledCategories.contains(.brush) ? (drawnItems[.brush]?.name ?? "") : "",
            soap: enabledCategories.contains(.soap) ? (drawnItems[.soap]?.name ?? "") : "",
            preShave: enabledCategories.contains(.preShave) ? (drawnItems[.preShave]?.name ?? "") : "",
            afterShave: enabledCategories.contains(.afterShave) ? (drawnItems[.afterShave]?.name ?? "") : "",
            bowl: enabledCategories.contains(.bowl) ? (drawnItems[.bowl]?.name ?? "") : ""
        )
    }
}

private struct DrawSlotCard: View {
    @Environment(\.colorScheme) private var scheme

    let category: GearCategory
    let item: GearItem?
    let isLocked: Bool
    let matchingRazor: GearItem?
    let matchingBlade: GearItem?
    var matchingSoap: GearItem? = nil
    let choices: [GearItem]
    let onSelect: (GearItem) -> Void
    @State private var menuSort: GearSortMode = .usageCount
    private var eligibleCount: Int { choices.count }
    let onToggleLock: () -> Void
    let onRollSingle: () -> Void

    private var compatibilityNote: String? {
        if category == .blade, let rt = matchingRazor?.razorType {
            if !rt.requiresBlade {
                return L10n.t("直剃无需刀片", "No blade needed for Straight")
            }
            if let bt = rt.matchingBladeType {
                return L10n.t("匹配 \(bt.displayName) 刀片", "Matched: \(bt.displayName)")
            }
        }
        if category == .razor, let bt = matchingBlade?.bladeType {
            return L10n.t("限定适配 \(bt.displayName) 刀片", "Restricted to \(bt.displayName) razors")
        }
        if category == .afterShave, let soap = matchingSoap, let current = item {
            return AftershaveScentMatcher.matchTier(soap: soap, aftershave: current).badgeText
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(category.singularName)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text("\(eligibleCount)")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.tertiary)

                Spacer()

                Menu {
                    GearChoiceMenu(items: choices, sort: $menuSort, onSelect: onSelect)
                } label: {
                    Image(systemName: "list.bullet")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L10n.t("选择器材", "Choose Gear"))
                .help(L10n.t("选择器材", "Choose Gear"))
                .disabled(isLocked || choices.isEmpty)

                Button(action: onToggleLock) {
                    Image(systemName: isLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 14))
                        .foregroundStyle(isLocked ? ShaveTheme.accent : .secondary)
                        .frame(width: 30, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isLocked ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(item == nil)
                .help(isLocked ? L10n.t("解锁", "Unlock") : L10n.t("锁定", "Lock"))

                Button(action: onRollSingle) {
                    Text(L10n.t("单抽", "Roll"))
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(ShaveTheme.subtleSurface(scheme))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isLocked || eligibleCount == 0)
            }

            if let note = compatibilityNote {
                TagPill(text: note, color: ShaveTheme.accent)
            }

            if let item = item {
                HStack(alignment: .center, spacing: 11) {
                    BrandAvatarView(brand: item.brand, size: 38, maxWidth: 60, category: category, alignment: .leading)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            let brand = GearCardText.brandLabel(brand: item.brand, model: item.model)
                            if let brand {
                                Text(brand)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            if category == .brush, let hb = item.handleBrand, !hb.isEmpty {
                                if brand != nil {
                                    Text("×")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.tertiary)
                                }
                                Text(L10n.handleTag(hb))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.primary.opacity(0.8))
                            }
                        }
                        HStack(spacing: 7) {
                            Text(item.model)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            if category == .brush, let ks = item.knotSize, !ks.isEmpty {
                                Text(ks)
                                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(ShaveTheme.accentSoft))
                                    .foregroundStyle(ShaveTheme.accent)
                                    .fixedSize()
                            }
                            if category.supportsSample && item.isSample {
                                TagPill(text: L10n.t("小样", "Sample"), color: ShaveTheme.slate)
                                    .fixedSize()
                            }
                        }
                    }
                }

                let tags = GearSpecFormatter.specTags(for: item, onCard: true)
                if !tags.isEmpty {
                    FlowLayout(spacing: 6, lineSpacing: 6) {
                        ForEach(Array(tags.enumerated()), id: \.offset) { _, t in
                            TagPill(text: t, neutral: true)
                        }
                    }
                }

                Spacer(minLength: 0)

                HStack {
                    Text(L10n.t("\(item.count) 次", "\(item.count) uses"))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !item.lastUsedDate.isEmpty {
                        Text(item.lastUsedDate)
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Spacer(minLength: 6)
                    Text(emptyMessage)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 176, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(ShaveTheme.cardBackground(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(isLocked ? ShaveTheme.accent.opacity(0.55) : ShaveTheme.cardBorder(scheme), lineWidth: isLocked ? 1.4 : 1)
        )
    }

    private var emptyMessage: String {
        if category == .blade, let rt = matchingRazor?.razorType, !rt.requiresBlade {
            return L10n.t("直剃无需匹配刀片", "Straight razor requires no blade")
        }
        if eligibleCount == 0 {
            if category == .blade {
                return L10n.t("无匹配库存刀片", "No matching in-stock blades")
            }
            if category == .razor && matchingBlade != nil {
                return L10n.t("无匹配当前锁定刀片的在用剃须刀", "No active razor matches the locked blade")
            }
            return L10n.t("无在用\(category.singularName)", "No active \(category.displayName.lowercased())")
        }
        return L10n.t("点击抽签或让 AI 推荐", "Tap Roll or ask AI")
    }
}
