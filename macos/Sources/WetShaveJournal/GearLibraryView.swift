import SwiftUI

enum GearViewMode: String, CaseIterable, Identifiable {
    case single = "按单品"
    case byBrand = "按品牌"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .single: return L10n.t("按单品", "Items")
        case .byBrand: return L10n.t("按品牌", "Brands")
        }
    }
}

struct GearLibraryView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    @Binding var collapsedBrandsByCategory: [GearCategory: Set<String>]
    let onOpenJournalEntry: (String) -> Void

    @State private var selectedCategory: GearCategory = .razor
    @AppStorage("WetShaveJournal.gearView") private var viewMode: GearViewMode = .byBrand
    private(set) var sizing = GearCardSizing()
    @State private var sortMode: GearSortMode = .usageCount
    @State private var prioritizeActive: Bool = true
    @State private var searchText: String = ""
    @State private var onlyPending: Bool = false

    // 剃须刀多级筛选（filterMaterial 始终保存底层中文材质键，界面展示统一经 L10n 翻译）
    @State private var filterRazorType: RazorType? = nil
    @State private var filterAdjustableOnly: Bool = false
    @State private var filterSlantOnly: Bool = false
    @State private var filterPlateType: PlateType? = nil
    @State private var filterMaterial: String = ""

    // 刀片筛选
    @State private var filterBladeType: BladeType? = nil

    // 剃须刷多级筛选
    @State private var filterBrushMaterial: BrushMaterial? = nil
    @State private var filterBadgerTreatment: BadgerTreatment? = nil
    @State private var filterBadgerBand: BadgerBand? = nil
    @State private var filterKnotShape: BrushKnotShape? = nil

    // 剃须皂 / 须后小样筛选
    @State private var filterSampleOnly: Bool = false

    // 通用状态筛选
    @State private var filterStatus: GearStatus? = nil
    @State private var productFilters: [GearProductField: String] = [:]

    @State private var editingItem: GearItem? = nil
    @State private var itemToDelete: GearItem? = nil
    @State private var showNewGearSheet: Bool = false
    @State private var showAIAuditSheet: Bool = false
    @State private var showMetadataReview = false

    private var rawItems: [GearItem] {
        store.gearItems(for: selectedCategory)
    }

    private var availableMaterials: [String] {
        Array(Set(rawItems.compactMap { $0.material?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
    }

    private var pendingCountInCategory: Int {
        rawItems.filter(\.isPending).count
    }

    private var hasActiveFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || onlyPending
            || filterStatus != nil
            || filterRazorType != nil
            || filterAdjustableOnly
            || filterSlantOnly
            || filterPlateType != nil
            || !filterMaterial.isEmpty
            || filterBladeType != nil
            || filterBrushMaterial != nil
            || filterBadgerTreatment != nil
            || filterBadgerBand != nil
            || filterKnotShape != nil
            || filterSampleOnly
            || !productFilters.isEmpty
    }

    private var filteredItems: [GearItem] {
        items(matching: productFilters)
    }

    private func items(matching filters: [GearProductField: String]) -> [GearItem] {
        rawItems.filter { item in
            if onlyPending && !item.isPending { return false }
            if let st = filterStatus, item.status != st { return false }
            for (field, value) in filters {
                if field == .linkedSoap {
                    if (item.linkedSoapKey != nil) != (value == "linked") { return false }
                } else if value.isEmpty {
                    if !item.productValues(field).isEmpty { return false }
                } else if !item.productValues(field).contains(value) {
                    return false
                }
            }

            if selectedCategory == .razor {
                if let rt = filterRazorType, item.razorType != rt { return false }
                if filterAdjustableOnly && !item.isAdjustable { return false }
                if filterSlantOnly && !item.isSlant { return false }
                if let pt = filterPlateType, item.plateType != pt { return false }
                if !filterMaterial.isEmpty, item.material != filterMaterial { return false }
            } else if selectedCategory == .blade {
                if let bt = filterBladeType, item.bladeType != bt { return false }
            } else if selectedCategory == .brush {
                if let bm = filterBrushMaterial, item.brushMaterial != bm { return false }
                if filterBrushMaterial == .badger || filterBrushMaterial == nil {
                    if let bt = filterBadgerTreatment, item.badgerTreatment != bt { return false }
                    if let bb = filterBadgerBand, item.badgerBand != bb { return false }
                }
                if let sh = filterKnotShape, item.knotShape != sh { return false }
            } else if selectedCategory.supportsSample {
                if filterSampleOnly && !item.isSample { return false }
            }

            let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if q.isEmpty { return true }
            let matMatch: Bool = {
                guard let m = item.material else { return false }
                return m.lowercased().contains(q) || L10n.materialDisplay(m).lowercased().contains(q)
            }()
            return item.name.lowercased().contains(q)
                || item.brand.lowercased().contains(q)
                || L10n.brandDisplay(item.brand).lowercased().contains(q)
                || item.model.lowercased().contains(q)
                || (item.handleBrand?.lowercased().contains(q) ?? false)
                || matMatch
                || (item.soapBase?.localizedCaseInsensitiveContains(q) ?? false)
                || (item.scentNotes?.localizedCaseInsensitiveContains(q) ?? false)
                || (q == "东方调" && item.productValues(.scentFamilies) == ["琥珀调"])
                || GearProductField.fields(for: selectedCategory).filter { $0 != .linkedSoap }.contains { field in
                    item.productValues(field).contains {
                        $0.localizedCaseInsensitiveContains(q) || field.display($0).localizedCaseInsensitiveContains(q)
                    }
                }
                || (item.gapOrSpec?.lowercased().contains(q) ?? false)
                || (item.notes?.lowercased().contains(q) ?? false)
        }
    }

    private var sortedItems: [GearItem] {
        GearOrdering.sortItems(filteredItems, by: sortMode, prioritizeActive: prioritizeActive)
    }

    private var groupedByBrand: [BrandGroup] {
        GearOrdering.brandGroups(for: filteredItems, by: sortMode, prioritizeActive: prioritizeActive)
    }

    private var singleViewTypeSections: [GearTypeSection]? {
        guard viewMode == .single, sortMode == .specType else { return nil }
        return GearOrdering.typeSections(
            for: filteredItems,
            category: selectedCategory,
            prioritizeActive: prioritizeActive
        )
    }

    private var sortMenu: some View {
        let activeFirstTitle = selectedCategory == .blade
            ? L10n.t("有库存优先（无库存沉底）", "In Stock First (Out of Stock Last)")
            : L10n.t("在用优先（已出沉底）", "Active First (Sold Last)")

        return Menu {
            ForEach(GearSortMode.allCases) { mode in
                Button {
                    sortMode = mode
                } label: {
                    if sortMode == mode {
                        Label(mode.label, systemImage: "checkmark")
                    } else {
                        Text(mode.label)
                    }
                }
            }

            Divider()

            Button {
                prioritizeActive.toggle()
            } label: {
                if prioritizeActive {
                    Label(activeFirstTitle, systemImage: "checkmark")
                } else {
                    Text(activeFirstTitle)
                }
            }
        } label: {
            DropdownPillLabel(
                title: sortMode.label,
                systemImage: "arrow.up.arrow.down",
                active: sortMode != .usageCount || !prioritizeActive,
                useGlass: true
            )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(
            L10n.t(
                "排序：\(sortMode.label) · \(prioritizeActive ? "在用优先" : "不区分状态")",
                "Sort: \(sortMode.label) · \(prioritizeActive ? "Active First" : "All Statuses")"
            )
        )
    }

    private func gearCardCell(for item: GearItem) -> some View {
        return GearCardView(item: item, onEdit: { editingItem = item }, onOpenJournalEntry: onOpenJournalEntry)
            .contextMenu {
                Button {
                    editingItem = item
                } label: {
                    Label(L10n.t("编辑器材", "Edit Gear"), systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) {
                    itemToDelete = item
                } label: {
                    Label(L10n.t("删除器材", "Delete Gear"), systemImage: "trash")
                }
                .disabled(store.isReadOnlyProtected)
            }
    }

    var body: some View {
        let _ = store.language
        let category = selectedCategory
        let brandGroups = viewMode == .byBrand ? groupedByBrand : []
        VStack(spacing: 0) {
            // 顶部：分类切换 + 视图模式 + AI 体检 + 新增
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(GearCategory.allCases) { cat in
                                let active = selectedCategory == cat
                                Button {
                                    selectedCategory = cat
                                    resetCategoryFilters()
                                } label: {
                                    Text(cat.displayName)
                                        .font(.system(size: 14.5, weight: active ? .semibold : .medium))
                                        .padding(.horizontal, 14.5)
                                        .padding(.vertical, 8)
                                        .background(
                                            Capsule().fill(active ? ShaveTheme.accent : ShaveTheme.cardBackground(scheme))
                                        )
                                        .overlay(
                                            Capsule().stroke(active ? Color.clear : ShaveTheme.cardBorder(scheme), lineWidth: 1)
                                        )
                                        .foregroundStyle(active ? Color.white : .primary)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Picker("View Mode", selection: $viewMode) {
                        ForEach(GearViewMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 136)

                    if category.supportsMetadata {
                        MetadataBatchButton(batch: store.metadataBatch) { method in
                            let soaps = category == .afterShave ? store.gearItems(for: .soap) : []
                            let targets = rawItems.compactMap {
                                GearMetadataTarget(item: $0, in: store.database,
                                                   requesting: Set(GearMetadataField.allCases), soaps: soaps)
                            }
                            store.metadataBatch.start(targets, store: store, method: method)
                        } showReport: {
                            showMetadataReview = true
                        }
                        .disabled(store.isReadOnlyProtected)
                    }

                    Button {
                        showAIAuditSheet = true
                    } label: {
                        Label(L10n.t("AI 体检", "AI Audit"), systemImage: "sparkles")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isReadOnlyProtected)

                    Button {
                        showNewGearSheet = true
                    } label: {
                        Label(L10n.t("新增", "Add"), systemImage: "plus")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(store.isReadOnlyProtected)
                }

                // 搜索栏 + 筛选条 + 清除筛选
                HStack(spacing: 10) {
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                        TextField(selectedCategory.supportsSample
                                  ? L10n.t("搜索品牌、型号、香调、风格", "Brand, model, scent, style")
                                  : L10n.t("搜索品牌、型号、材质、手柄...", "Search brand, model, spec..."), text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14.5))
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(minWidth: 140, idealWidth: 210, maxWidth: 245)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.cardBackground(scheme)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if pendingCountInCategory > 0 || onlyPending {
                                ToggleChipButton(
                                    title: L10n.t("待确认 (\(pendingCountInCategory))", "Pending (\(pendingCountInCategory))"),
                                    isOn: $onlyPending,
                                    activeColor: ShaveTheme.amber
                                )
                            }

                            Menu {
                                Button(L10n.t("全部状态", "All Statuses")) { filterStatus = nil }
                                Divider()
                                ForEach(GearStatus.options(for: selectedCategory)) { st in
                                    Button(st.displayName) { filterStatus = st }
                                }
                            } label: {
                                FilterChipLabel(title: filterStatus?.displayName ?? L10n.t("状态", "Status"), active: filterStatus != nil)
                            }
                            .menuStyle(.borderlessButton)

                            if selectedCategory.supportsSample {
                                ToggleChipButton(
                                    title: L10n.t("小样", "Sample"),
                                    isOn: $filterSampleOnly,
                                    activeColor: ShaveTheme.slate
                                )
                            }

                            ForEach(GearProductField.fields(for: selectedCategory)) { field in
                                productFilter(field)
                            }

                            if selectedCategory == .razor {
                                Menu {
                                    Button(L10n.t("全部刀型", "All Types")) { filterRazorType = nil }
                                    Divider()
                                    ForEach(RazorType.allCases) { rt in
                                        Button(rt.displayName) { filterRazorType = rt }
                                    }
                                } label: {
                                    FilterChipLabel(title: filterRazorType?.shortLabel ?? L10n.t("刀型", "Type"), active: filterRazorType != nil)
                                }
                                .menuStyle(.borderlessButton)

                                ToggleChipButton(title: L10n.t("可调", "Adjustable"), isOn: $filterAdjustableOnly, activeColor: ShaveTheme.accent)
                                ToggleChipButton(title: "Slant", isOn: $filterSlantOnly, activeColor: ShaveTheme.accent)

                                Menu {
                                    Button(L10n.t("全部底板", "All Plates")) { filterPlateType = nil }
                                    Divider()
                                    ForEach(PlateType.allCases) { pt in
                                        Button(pt.displayName) { filterPlateType = pt }
                                    }
                                } label: {
                                    FilterChipLabel(title: filterPlateType?.rawValue ?? L10n.t("底板", "Plate"), active: filterPlateType != nil)
                                }
                                .menuStyle(.borderlessButton)

                                if !availableMaterials.isEmpty {
                                    Menu {
                                        Button(L10n.t("全部材质", "All Materials")) { filterMaterial = "" }
                                        Divider()
                                        ForEach(availableMaterials, id: \.self) { m in
                                            Button(L10n.materialDisplay(m)) { filterMaterial = m }
                                        }
                                    } label: {
                                        FilterChipLabel(
                                            title: filterMaterial.isEmpty ? L10n.t("材质", "Material") : L10n.materialDisplay(filterMaterial),
                                            active: !filterMaterial.isEmpty
                                        )
                                    }
                                    .menuStyle(.borderlessButton)
                                }
                            } else if selectedCategory == .blade {
                                Menu {
                                    Button(L10n.t("全部刀片类型", "All Blade Types")) { filterBladeType = nil }
                                    Divider()
                                    ForEach(BladeType.allCases) { bt in
                                        Button(bt.displayName) { filterBladeType = bt }
                                    }
                                } label: {
                                    FilterChipLabel(title: filterBladeType?.displayName ?? L10n.t("刀片类型", "Type"), active: filterBladeType != nil)
                                }
                                .menuStyle(.borderlessButton)
                            } else if selectedCategory == .brush {
                                Menu {
                                    Button(L10n.t("全部刷毛", "All Hair")) {
                                        filterBrushMaterial = nil
                                        filterBadgerTreatment = nil
                                        filterBadgerBand = nil
                                    }
                                    Divider()
                                    ForEach(BrushMaterial.allCases) { bm in
                                        Button(bm.displayName) { filterBrushMaterial = bm }
                                    }
                                } label: {
                                    FilterChipLabel(title: filterBrushMaterial?.displayName ?? L10n.t("刷毛", "Hair"), active: filterBrushMaterial != nil)
                                }
                                .menuStyle(.borderlessButton)

                                if filterBrushMaterial == nil || filterBrushMaterial == .badger {
                                    Menu {
                                        Button(L10n.t("全部处理", "All Tips")) { filterBadgerTreatment = nil }
                                        Divider()
                                        ForEach(BadgerTreatment.allCases) { bt in
                                            Button(bt.displayName) { filterBadgerTreatment = bt }
                                        }
                                    } label: {
                                        FilterChipLabel(title: filterBadgerTreatment?.displayName ?? L10n.t("处理", "Tips"), active: filterBadgerTreatment != nil)
                                    }
                                    .menuStyle(.borderlessButton)

                                    Menu {
                                        Button(L10n.t("全部段数", "All Bands")) { filterBadgerBand = nil }
                                        Divider()
                                        ForEach(BadgerBand.allCases) { bb in
                                            Button(bb.displayName) { filterBadgerBand = bb }
                                        }
                                    } label: {
                                        FilterChipLabel(title: filterBadgerBand?.displayName ?? L10n.t("段数", "Band"), active: filterBadgerBand != nil)
                                    }
                                    .menuStyle(.borderlessButton)
                                }

                                Menu {
                                    Button(L10n.t("全部毛型", "All Shapes")) { filterKnotShape = nil }
                                    Divider()
                                    ForEach(BrushKnotShape.allCases) { sh in
                                        Button(sh.displayName) { filterKnotShape = sh }
                                    }
                                } label: {
                                    FilterChipLabel(title: filterKnotShape?.displayName ?? L10n.t("毛型", "Shape"), active: filterKnotShape != nil)
                                }
                                .menuStyle(.borderlessButton)
                            }

                            if hasActiveFilters {
                                Button {
                                    resetAllFilters()
                                } label: {
                                    Text(L10n.t("清除筛选", "Clear"))
                                        .font(.system(size: 12.5, weight: .medium))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                        .foregroundStyle(ShaveTheme.accent)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    GearCardScaleControl()
                    sortMenu

                    if !store.database.pending.isEmpty {
                        Button {
                            Task { await store.recognizeAllPending() }
                        } label: {
                            Label(
                                store.isRecognizingBatch ? L10n.t("识别中...", "Working...") : L10n.t("识别待确认", "Identify Pending"),
                                systemImage: store.aiConfig.isReady ? "sparkles" : "globe"
                            )
                            .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isRecognizingBatch || store.isReadOnlyProtected)
                    }
                }

                if !brandGroups.isEmpty {
                    brandExpansionControls(brandIDs: Set(brandGroups.map(\.id)), category: category)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)

            Divider()

            // 主体内容区
            if filteredItems.isEmpty {
                VStack {
                    Spacer(minLength: 0)
                    ContentUnavailableView {
                        Label(L10n.t("无符合条件的\(selectedCategory.displayName)", "No Matching \(selectedCategory.displayName)"), systemImage: selectedCategory.icon)
                    } actions: {
                        if hasActiveFilters {
                            Button(L10n.t("清除筛选", "Clear Filters")) { resetAllFilters() }
                                .buttonStyle(.bordered)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewMode == .single {
                let gridColumns = sizing.columns
                ScrollView {
                    if let typeSections = singleViewTypeSections {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(typeSections) { section in
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack(spacing: 8) {
                                        Text(section.title)
                                            .font(.system(size: 15.5, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        TagPill(text: "\(section.items.count)", neutral: true)
                                            .fixedSize()
                                        Spacer(minLength: 0)
                                    }

                                    LazyVGrid(columns: gridColumns, spacing: 12) {
                                        ForEach(section.items) { item in
                                            gearCardCell(for: item)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(20)
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: 12) {
                            ForEach(sortedItems) { item in
                                gearCardCell(for: item)
                            }
                        }
                        .padding(20)
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(brandGroups) { group in
                            BrandSectionView(
                                group: group,
                                category: category,
                                isReadOnlyProtected: store.isReadOnlyProtected,
                                onSelectItem: { editingItem = $0 },
                                onDeleteItem: { itemToDelete = $0 },
                                onOpenJournalEntry: onOpenJournalEntry,
                                isExpanded: Binding(
                                    get: { !collapsedBrandsByCategory[category, default: []].contains(group.id) },
                                    set: { setBrandsExpanded($0, ids: [group.id], category: category) }
                                )
                            )
                        }
                    }
                    .padding(20)
                }
            }
        }
        .sheet(item: $editingItem) { item in
            GearEditorSheet(item: item)
                .environmentObject(store)
        }
        .sheet(isPresented: $showNewGearSheet) {
            GearEditorSheet(item: nil, defaultCategory: selectedCategory)
                .environmentObject(store)
        }
        .sheet(isPresented: $showAIAuditSheet) {
            AIHealthCheckSheet(initialCategory: selectedCategory)
                .environmentObject(store)
        }
        .sheet(isPresented: $showMetadataReview) {
            if let report = store.metadataBatch.report {
                GearMetadataReviewSheet(targets: [], batchReport: report, onApplied: store.metadataBatch.clear)
                    .environmentObject(store)
            }
        }
        .gearDeleteConfirmation(targetItem: $itemToDelete)
    }

    private func setBrandsExpanded(_ expanded: Bool, ids: Set<String>, category: GearCategory) {
        if expanded {
            collapsedBrandsByCategory[category, default: []].subtract(ids)
        } else {
            collapsedBrandsByCategory[category, default: []].formUnion(ids)
        }
    }

    private func brandExpansionControls(brandIDs: Set<String>, category: GearCategory) -> some View {
        let collapsed = collapsedBrandsByCategory[category, default: []]
        return HStack(spacing: 7) {
            Spacer(minLength: 0)
            Button(L10n.t("全部展开", "Expand All"), systemImage: "chevron.down") {
                withAnimation(.easeInOut(duration: 0.18)) {
                    setBrandsExpanded(true, ids: brandIDs, category: category)
                }
            }
            .disabled(brandIDs.isDisjoint(with: collapsed))

            Button(L10n.t("全部收起", "Collapse All"), systemImage: "chevron.up") {
                withAnimation(.easeInOut(duration: 0.18)) {
                    setBrandsExpanded(false, ids: brandIDs, category: category)
                }
            }
            .disabled(brandIDs.isSubset(of: collapsed))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func productFilter(_ field: GearProductField) -> some View {
        let values = if field == .ingredients {
            Set(rawItems.flatMap { $0.productValues(field) }).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending })
        } else if field == .linkedSoap {
            ["linked", "unlinked"]
        } else {
            field.options
        }
        let selected = productFilters[field]
        return Menu {
            Button(L10n.t("全部", "All")) { productFilters[field] = nil }
            if field == .scentFamilies || field == .shavingStyle {
                scentFilterOptions(field)
            } else {
                ForEach(values, id: \.self) { value in
                    Button(productFilterLabel(field, value: value)) { productFilters[field] = value }
                }
            }
        } label: {
            FilterChipLabel(title: selected.map { productFilterLabel(field, value: $0) } ?? field.label,
                            active: selected != nil)
        }
        .menuStyle(.borderlessButton)
        .disabled(values.isEmpty)
    }

    @ViewBuilder
    private func scentFilterOptions(_ field: GearProductField) -> some View {
        let matches = items(matching: productFilters.filter { $0.key != field })
        let counts = Dictionary(grouping: matches) { $0.productValues(field).first ?? "" }.mapValues(\.count)
        if field == .scentFamilies {
            ForEach(ScentTaxonomy.groups) { group in
                let used = group.choices.map(\.0).filter { counts[$0] != nil }
                if !used.isEmpty {
                    Section(group.label) {
                        ForEach(used, id: \.self) { scentFilterChoice(field, $0, counts) }
                    }
                }
            }
            Divider()
            scentFilterChoice(field, "无香", counts)
        } else {
            ForEach(field.options, id: \.self) { scentFilterChoice(field, $0, counts) }
        }
        scentFilterChoice(field, "", counts)
    }

    @ViewBuilder
    private func scentFilterChoice(_ field: GearProductField, _ value: String, _ counts: [String: Int]) -> some View {
        if let count = counts[value] {
            Button {
                productFilters[field] = productFilters[field] == value ? nil : value
            } label: {
                let title = productFilterLabel(field, value: value) + " · \(count)"
                if productFilters[field] == value { Label(title, systemImage: "checkmark") }
                else { Text(title) }
            }
        }
    }

    private func productFilterLabel(_ field: GearProductField, value: String) -> String {
        if value.isEmpty {
            return field == .scentFamilies ? L10n.t("未分类", "Unclassified") : L10n.t("未标风格", "No style set")
        }
        if field == .linkedSoap {
            return value == "linked" ? L10n.t("已关联", "Linked") : L10n.t("未关联", "Unlinked")
        }
        return field.display(value)
    }

    private func resetCategoryFilters() {
        productFilters.removeAll()
        filterRazorType = nil
        filterAdjustableOnly = false
        filterSlantOnly = false
        filterPlateType = nil
        filterMaterial = ""
        filterBladeType = nil
        filterBrushMaterial = nil
        filterBadgerTreatment = nil
        filterBadgerBand = nil
        filterKnotShape = nil
        filterSampleOnly = false
        filterStatus = nil
        onlyPending = false
    }

    private func resetAllFilters() {
        searchText = ""
        resetCategoryFilters()
    }
}

private struct ToggleChipButton: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    @Binding var isOn: Bool
    var activeColor: Color = ShaveTheme.accent

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Text(title)
                .font(.system(size: 13.5, weight: isOn ? .semibold : .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6.5)
                .background(
                    Capsule().fill(isOn ? activeColor.opacity(0.14) : ShaveTheme.subtleSurface(scheme))
                )
                .overlay(
                    Capsule().stroke(isOn ? activeColor.opacity(0.42) : Color.clear, lineWidth: 1)
                )
                .foregroundStyle(isOn ? activeColor : .primary)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct FilterChipLabel: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let active: Bool

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .bold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6.5)
        .background(Capsule().fill(active ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme)))
        .foregroundStyle(active ? ShaveTheme.accent : .primary)
        .contentShape(Capsule())
    }
}

private struct BrandSectionView: View {
    private(set) var sizing = GearCardSizing()
    @EnvironmentObject private var store: JournalStore
    @Environment(\.colorScheme) private var scheme
    let group: BrandGroup
    let category: GearCategory
    let isReadOnlyProtected: Bool
    let onSelectItem: (GearItem) -> Void
    let onDeleteItem: (GearItem) -> Void
    let onOpenJournalEntry: (String) -> Void
    @Binding var isExpanded: Bool
    @State private var showsUsageHistory = false

    private var usageBadge: some View {
        TagPill(text: L10n.t("\(group.totalUses) 次", "\(group.totalUses) uses"), color: ShaveTheme.accent)
            .fixedSize()
    }

    @ViewBuilder
    private var usageHistoryButton: some View {
        if group.totalUses > 0 {
            Button {
                showsUsageHistory.toggle()
            } label: {
                usageBadge
            }
            .buttonStyle(.plain)
            .help(L10n.t("查看品牌使用历史", "View Brand Usage History"))
            .accessibilityLabel(L10n.t("品牌使用历史，\(group.totalUses) 次", "Brand usage history, \(group.totalUses) uses"))
            .popover(isPresented: $showsUsageHistory, arrowEdge: .top) {
                GearUsageHistoryPopover(
                    title: L10n.t("品牌使用历史", "Brand Usage History"),
                    subtitle: "\(L10n.brandDisplay(group.brand)) · \(category.displayName)",
                    history: store.catalogSnapshot.usageHistory(for: group),
                    preferredWidth: 320,
                    rowHeight: 52,
                    onSelect: { entryID in
                        showsUsageHistory = false
                        onOpenJournalEntry(entryID)
                    }
                ) { use in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.gearUseDate(use.date))
                        Text(use.gearNames.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 5)
                }
            }
        } else {
            usageBadge
        }
    }

    private func toggleExpansion() {
        withAnimation(.easeInOut(duration: 0.18)) {
            isExpanded.toggle()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 11) {
                Button(action: toggleExpansion) {
                    HStack(spacing: 11) {
                        BrandAvatarView(brand: group.brand, size: 34, maxWidth: 56, category: category, alignment: .leading)

                        Text(L10n.brandDisplay(group.brand))
                            .font(.system(size: 18.5, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        TagPill(text: L10n.t("\(group.items.count) 款", "\(group.items.count)"), neutral: true)
                            .fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                usageHistoryButton

                Button(action: toggleExpansion) {
                    HStack {
                        Spacer(minLength: 0)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? L10n.t("收起品牌器材", "Collapse Brand Gear") : L10n.t("展开品牌器材", "Expand Brand Gear"))
            }

            if isExpanded {
                LazyVGrid(
                    columns: sizing.columns,
                    spacing: 12
                ) {
                    ForEach(group.items) { item in
                        GearCardView(item: item, onEdit: { onSelectItem(item) }, onOpenJournalEntry: onOpenJournalEntry)
                            .contextMenu {
                                Button {
                                    onSelectItem(item)
                                } label: {
                                    Label(L10n.t("编辑器材", "Edit Gear"), systemImage: "pencil")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    onDeleteItem(item)
                                } label: {
                                    Label(L10n.t("删除器材", "Delete Gear"), systemImage: "trash")
                                }
                                .disabled(isReadOnlyProtected)
                            }
                    }
                }
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(ShaveTheme.cardBackground(scheme).opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1)
        )
    }
}
