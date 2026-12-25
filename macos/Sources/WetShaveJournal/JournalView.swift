import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct JournalFilters {
    var searchText = ""
    var result: ShaveResult?
    var irritation: IrritationLevel?

    var interval: ShaveIntervalBucket?

    var activeCount: Int {
        [!searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
         result != nil, irritation != nil, interval != nil].filter { $0 }.count
    }

    var isActive: Bool { activeCount > 0 }

    func apply(to entries: [JournalEntry], snapshot: StatisticsSnapshot) -> [JournalEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty && interval == nil && result == nil && irritation == nil { return entries }
        let parsedMap = snapshot.parsedProcessByEntryID
        return entries.filter { entry in
            if let interval, snapshot.intervalByEntryID[entry.id] != interval { return false }
            if result != nil || irritation != nil {
                let proc = parsedMap[entry.id] ?? ProcessParser.parse(entry.processText)
                if let res = result, proc.result != res { return false }
                if let irr = irritation, proc.irritation != irr { return false }
            }
            if q.isEmpty { return true }
            if entry.date.lowercased().contains(q) { return true }
            return entry.fields.contains { $0.value.lowercased().contains(q) }
        }
    }
}

struct JournalEntryJump {
    let entry: JournalEntry
    let clearsFilters: Bool

    init?(entryID: String, entries: [JournalEntry], visibleEntries: [JournalEntry]) {
        guard let entry = entries.first(where: { $0.id == entryID }) else { return nil }
        self.entry = entry
        clearsFilters = !visibleEntries.contains(where: { $0.id == entryID })
    }
}

struct JournalView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    @Binding var entryToReveal: String?
    @Binding var filters: JournalFilters
    let onCreateNew: () -> Void

    @State private var selectedEntryID: String?
    @FocusState private var focusedEntryID: String?
    @State private var editingEntry: JournalEntry? = nil
    @State private var sharingEntry: JournalEntry? = nil
    @State private var inspectingGearItem: GearItem? = nil
    @State private var entryToDelete: JournalEntry? = nil
    @State private var listWidth: CGFloat = 385
    @State private var availableWidth: CGFloat = 900
    @State private var compactShowingDetail: Bool = false

    // 日历定位状态
    @State private var showCalendarPopover: Bool = false
    @State private var calendarDisplayedMonth: Date = Date()
    @State private var selectedEmptyDateISO: String? = nil
    @State private var backfillDateTarget: BackfillDateTarget? = nil
    @State private var scrollTargetID: String? = nil
    @State private var scrollRequestToken: UUID = UUID()

    private var usesCompactSingleColumn: Bool {
        availableWidth > 0 && availableWidth < 620
    }

    private struct BackfillDateTarget: Identifiable {
        let id: String
        let date: Date
    }

    private var entriesByDate: [String: [JournalEntry]] {
        store.statisticsSnapshot.entriesByDate
    }

    @ViewBuilder
    private func listPane(entries: [JournalEntry], activeEntry: JournalEntry?) -> some View {
        VStack(spacing: 0) {
            JournalSearchBar(filters: $filters, count: entries.count) {
                Button {
                    if !showCalendarPopover {
                        calendarDisplayedMonth = activeEntry?.parsedDate ?? Date()
                        selectedEmptyDateISO = nil
                    }
                    showCalendarPopover.toggle()
                } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(showCalendarPopover ? ShaveTheme.accent : .primary)
                        .frame(width: 37, height: 37)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .accessibilityLabel(L10n.t("日历定位", "Calendar Jump"))
                .help(L10n.t("日历定位", "Calendar Jump"))
                .popover(isPresented: $showCalendarPopover, arrowEdge: .bottom) {
                    JournalCalendarPopover(
                        entriesByDate: entriesByDate,
                        activeDateISO: activeEntry?.date,
                        displayedMonth: $calendarDisplayedMonth,
                        selectedEmptyDateISO: $selectedEmptyDateISO,
                        onSelectRecordedDate: { _, dayEntries in
                            jumpToRecordedDate(dayEntries: dayEntries)
                        },
                        onRequestBackfill: { isoDate, date in
                            showCalendarPopover = false
                            selectedEmptyDateISO = nil
                            backfillDateTarget = BackfillDateTarget(id: isoDate, date: date)
                        }
                    )
                    .environmentObject(store)
                }
            }

            if entries.isEmpty {
                VStack {
                    Spacer(minLength: 0)
                    ContentUnavailableView(
                        store.database.entries.isEmpty
                            ? L10n.t("还没有湿剃日记", "No Shave Entries")
                            : L10n.t("无匹配记录", "No Matching Entries"),
                        systemImage: "book.closed",
                        description: Text(
                            store.database.entries.isEmpty
                                ? L10n.t("点击工具栏的「＋」开始记录", "Click New SOTD to log your first shave")
                                : L10n.t("尝试更换关键词或清除筛选", "Try another keyword or clear filters")
                        )
                    )
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 11) {
                            ForEach(entries) { entry in
                                entryRow(entry, entries: entries, activeEntryID: activeEntry?.id, proxy: proxy)
                            }
                        }
                        .padding(13)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: scrollRequestToken, initial: true) { _, _ in
                        guard let targetID = scrollTargetID else { return }
                        DispatchQueue.main.async {
                            withAnimation(.easeInOut(duration: 0.24)) {
                                proxy.scrollTo(targetID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private func openEntry(_ entry: JournalEntry, editing: Bool = false) {
        selectedEntryID = entry.id
        focusedEntryID = entry.id
        if usesCompactSingleColumn { compactShowingDetail = true }
        if editing { editingEntry = entry }
    }

    private func moveSelection(from id: String, by step: Int, entries: [JournalEntry], proxy: ScrollViewProxy) -> KeyPress.Result {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return .ignored }
        let next = index + step
        guard entries.indices.contains(next) else { return .handled }
        let nextID = entries[next].id
        selectedEntryID = nextID
        proxy.scrollTo(nextID)
        focusedEntryID = nextID
        return .handled
    }

    private func entryRow(_ entry: JournalEntry, entries: [JournalEntry], activeEntryID: String?, proxy: ScrollViewProxy) -> some View {
        let selected = usesCompactSingleColumn ? focusedEntryID == entry.id : activeEntryID == entry.id
        return EntryRowCard(entry: entry, isSelected: selected)
            .id(entry.id)
            .focusable(interactions: .activate)
            .focused($focusedEntryID, equals: entry.id)
            .onKeyPress(keys: [.upArrow, .downArrow, .return, .space]) { press in
                guard press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
                switch press.key {
                case .upArrow: return moveSelection(from: entry.id, by: -1, entries: entries, proxy: proxy)
                case .downArrow: return moveSelection(from: entry.id, by: 1, entries: entries, proxy: proxy)
                case .return, .space:
                    if press.phase == .down { openEntry(entry) }
                    return .handled
                default: return .ignored
                }
            }
            .onTapGesture(count: 2) { openEntry(entry, editing: true) }
            .onTapGesture { openEntry(entry) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction { openEntry(entry) }
            .contextMenu {
                Button {
                    selectedEntryID = entry.id
                    editingEntry = entry
                } label: {
                    Label(L10n.t("编辑", "Edit"), systemImage: "pencil")
                }
                Menu {
                    ForEach(SOTDTextExportFormat.allCases) { format in
                        Button(format.menuTitle) {
                            copySOTD(entry, format: format)
                        }
                    }
                } label: {
                    Label(L10n.t("复制文案", "Copy Text"), systemImage: "doc.on.doc")
                }
                Button {
                    selectedEntryID = entry.id
                    sharingEntry = entry
                } label: {
                    Label(L10n.t("生成分享图", "Share Card"), systemImage: "photo.artframe")
                }
                Divider()
                Button(role: .destructive) {
                    entryToDelete = entry
                } label: {
                    Label(L10n.t("删除", "Delete"), systemImage: "trash")
                }
            }
    }

    @ViewBuilder
    private func detailPane(entry activeEntry: JournalEntry?, showBackButton: Bool) -> some View {
        if let entry = activeEntry {
            EntryDetailPane(
                entry: entry,
                onBackToList: showBackButton ? { compactShowingDetail = false } : nil,
                onInspectGear: { inspectingGearItem = $0 },
                onSelectHistoryEntry: { revealEntry($0) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            VStack(spacing: 16) {
                if showBackButton {
                    HStack {
                        Button {
                            compactShowingDetail = false
                        } label: {
                            Label(L10n.t("返回日记列表", "Back to Entries"), systemImage: "chevron.left")
                                .font(.system(size: 14, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        Spacer()
                    }
                    .padding([.top, .horizontal], 16)
                }
                Spacer(minLength: 0)
                ContentUnavailableView {
                    Label(
                        store.database.entries.isEmpty
                            ? L10n.t("湿剃日记", "WetShave Journal")
                            : L10n.t("选择一篇日记", "Select an Entry"),
                        systemImage: "text.book.closed"
                    )
                } actions: {
                    Button {
                        onCreateNew()
                    } label: {
                        Label(L10n.t("记一次 SOTD", "New SOTD"), systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ShaveTheme.accent)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func toolbarLabel(_ title: String, icon: String) -> some View {
        if availableWidth >= 900 {
            Label(title, systemImage: icon).labelStyle(.titleAndIcon)
        } else {
            Label(title, systemImage: icon).labelStyle(.iconOnly)
        }
    }

    var body: some View {
        let _ = store.language
        let entries = filters.apply(to: store.database.entries, snapshot: store.statisticsSnapshot)
        let activeEntry = selectedEntryID.flatMap { id in entries.first(where: { $0.id == id }) } ?? entries.first
        Group {
            if usesCompactSingleColumn {
                if compactShowingDetail && activeEntry != nil {
                    detailPane(entry: activeEntry, showBackButton: true)
                } else {
                    listPane(entries: entries, activeEntry: activeEntry)
                }
            } else {
                HSplitView {
                    listPane(entries: entries, activeEntry: activeEntry)
                        .frame(minWidth: 250, idealWidth: 385, maxWidth: 405, maxHeight: .infinity, alignment: .top)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }

                    detailPane(entry: activeEntry, showBackButton: false)
                        .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { availableWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in availableWidth = w }
            }
        )
        .toolbar {
            if availableWidth >= 800 {
                ToolbarItem(placement: .navigation) {
                    Text(L10n.t("全部日记", "All Entries"))
                        .font(.system(size: 19, weight: .bold))
                        .frame(width: max(106, listWidth - 134), alignment: .leading)
                        .padding(.leading, 12)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItemGroup(placement: .navigation) {
                SyncNotesButton()
                Button(action: onCreateNew) {
                    Label(L10n.t("记一次 SOTD", "New SOTD"), systemImage: "plus")
                }
                .buttonStyle(.glassProminent).tint(ShaveTheme.accent)
                .help(L10n.t("记一次 SOTD", "New SOTD"))
                .disabled(store.isReadOnlyProtected)
            }
            if let entry = activeEntry, !usesCompactSingleColumn || compactShowingDetail {
                if availableWidth >= 740 {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItemGroup(placement: .primaryAction) {
                        let nav = JournalNavigation(entries: entries, current: entry.id)
                        Button {
                            if let id = nav.previous { revealEntry(id) }
                        } label: {
                            Label(L10n.t("上一篇", "Previous entry"), systemImage: "chevron.up")
                        }
                        .help(L10n.t("上一篇", "Previous entry")).disabled(nav.previous == nil)
                        Button {
                            if let id = nav.next { revealEntry(id) }
                        } label: {
                            Label(L10n.t("下一篇", "Next entry"), systemImage: "chevron.down")
                        }
                        .help(L10n.t("下一篇", "Next entry")).disabled(nav.next == nil)
                    }
                }
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        ForEach(SOTDTextExportFormat.allCases) { format in
                            Button(format.menuTitle) { copySOTD(entry, format: format) }
                        }
                    } label: {
                        toolbarLabel(L10n.t("复制", "Copy"), icon: "doc.on.doc")
                    }
                    .help(L10n.t("选择文案格式复制（默认省略个人备注）", "Copy text without personal notes"))
                    Button { sharingEntry = entry } label: {
                        toolbarLabel(L10n.t("生成分享图", "Share Card"), icon: "photo.artframe")
                    }
                    .help(L10n.t("生成分享图", "Share Card"))
                    Button { editingEntry = entry } label: {
                        toolbarLabel(L10n.t("编辑", "Edit"), icon: "square.and.pencil")
                    }
                    .help(L10n.t("编辑", "Edit"))
                    .disabled(store.isReadOnlyProtected)
                    Menu {
                        Button(role: .destructive) { entryToDelete = entry } label: {
                            Label(L10n.t("删除", "Delete"), systemImage: "trash")
                        }
                        .disabled(store.isReadOnlyProtected)
                    } label: {
                        Label(L10n.t("更多", "More"), systemImage: "ellipsis")
                    }
                    .help(L10n.t("更多", "More"))
                }
            }
        }
        .onChange(of: entryToReveal, initial: true) { _, entryID in
            guard let entryID else { return }
            revealEntry(entryID)
            entryToReveal = nil
        }
        .sheet(item: $editingEntry) { entry in
            EntryEditorSheet(editingEntry: entry)
                .environmentObject(store)
        }
        .sheet(item: $sharingEntry) { entry in
            SOTDShareSheet(entry: entry)
                .environmentObject(store)
        }
        .sheet(item: $inspectingGearItem) { item in
            GearEditorSheet(item: item, defaultCategory: item.category)
                .environmentObject(store)
        }
        .sheet(item: $backfillDateTarget) { target in
            EntryEditorSheet(editingEntry: nil, initialDate: target.date) { saved in
                if filters.isActive {
                    filters = JournalFilters()
                }
                selectedEntryID = saved.id
                scrollTargetID = saved.id
                scrollRequestToken = UUID()
            }
            .environmentObject(store)
        }
        .alert(L10n.t("删除这篇 SOTD 日记？", "Delete this SOTD entry?"), isPresented: Binding(
            get: { entryToDelete != nil },
            set: { if !$0 { entryToDelete = nil } }
        )) {
            Button(L10n.t("取消", "Cancel"), role: .cancel) { entryToDelete = nil }
            Button(L10n.t("删除", "Delete"), role: .destructive) {
                if let e = entryToDelete {
                    if case .success = store.deleteEntry(e), selectedEntryID == e.id {
                        selectedEntryID = nil
                        compactShowingDetail = false
                    }
                }
                entryToDelete = nil
            }
        } message: {
            Text(L10n.t("删除日记及照片关联。若启用云同步，其他设备也会同步删除。Apple 备忘录原件保留。", "Deletes the entry and its photo links, including on synced devices. The original Apple Note is kept."))
        }
    }

    private func jumpToRecordedDate(dayEntries: [JournalEntry]) {
        guard !dayEntries.isEmpty else { return }
        let target: JournalEntry
        if dayEntries.count > 1,
           let currentID = selectedEntryID,
           let currentIdx = dayEntries.firstIndex(where: { $0.id == currentID }) {
            target = dayEntries[(currentIdx + 1) % dayEntries.count]
        } else {
            target = dayEntries[0]
        }
        revealEntry(target.id)
    }

    private func revealEntry(_ entryID: String) {
        guard let jump = JournalEntryJump(
            entryID: entryID,
            entries: store.database.entries,
            visibleEntries: filters.apply(to: store.database.entries, snapshot: store.statisticsSnapshot)
        ) else {
            store.showToast(L10n.t("找不到这篇 SOTD 记录", "This SOTD entry could not be found"))
            return
        }
        if jump.clearsFilters {
            filters = JournalFilters()
            let date = jump.entry.date
            store.showToast(L10n.t("已清除冲突筛选并定位到 \(date)", "Cleared filters and jumped to \(date)"))
        }
        selectedEmptyDateISO = nil
        selectedEntryID = jump.entry.id
        if usesCompactSingleColumn {
            compactShowingDetail = true
        }
        scrollTargetID = jump.entry.id
        scrollRequestToken = UUID()
    }

    private func copySOTD(_ entry: JournalEntry, format: SOTDTextExportFormat = .standard) {
        let text = store.formatSOTDForSharing(entry, format: format, includeFreeNote: false)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.showToast(format.copiedToast, isLoading: false)
    }
}

private struct EntryRowCard: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let entry: JournalEntry
    let isSelected: Bool

    private struct RowGearSlot: Identifiable {
        let id: String
        let category: GearCategory
        let brand: String
        let shortName: String
        let fullLabel: String
    }

    private func buildGearSlots() -> [RowGearSlot] {
        var slots: [RowGearSlot] = []

        func appendSlot(category: GearCategory, rawValue: String) {
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "无", trimmed != "-" else { return }
            let (_, ov) = store.resolveGear(category: category, rawValue: trimmed)
            let displayModel = ov.displayModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let shortName = displayModel.isEmpty ? ov.name : displayModel
            let brandText = L10n.brandDisplay(ov.brand)
            let isGenericBrand = !GearCardText.hasBrand(ov.brand) || ov.brand == "仿刀"
            let fullLabel: String
            if isGenericBrand || shortName.lowercased().hasPrefix(brandText.lowercased()) {
                fullLabel = "\(category.singularName)：\(shortName)"
            } else {
                fullLabel = "\(category.singularName)：\(brandText) \(shortName)"
            }
            slots.append(
                RowGearSlot(
                    id: category.rawValue,
                    category: category,
                    brand: ov.brand,
                    shortName: shortName,
                    fullLabel: fullLabel
                )
            )
        }

        appendSlot(category: .razor, rawValue: entry.primaryRazor)
        appendSlot(category: .brush, rawValue: entry.brush)
        appendSlot(category: .soap, rawValue: entry.soap)
        appendSlot(category: .afterShave, rawValue: entry.afterShave)
        return slots
    }

    private var intervalLabel: String? {
        store.statisticsSnapshot.intervalByEntryID[entry.id]?.label(isEnglish: L10n.isEnglish)
    }

    private var dateLabel: some View {
        Text(entry.date)
            .font(.system(size: 14.5, weight: .semibold, design: .rounded))
            .foregroundStyle(isSelected ? ShaveTheme.readableInk(ShaveTheme.accent, scheme: scheme) : .primary)
            .fixedSize()
    }

    private func statusLabels(_ proc: ParsedProcess) -> some View {
        return HStack(spacing: 6) {
            if entry.hasSyncConflict == true {
                TagPill(text: L10n.t("同步冲突", "Conflict"), color: ShaveTheme.crimson)
            } else if entry.suspectedDuplicate == true {
                TagPill(text: L10n.t("疑似重复", "Dup?"), color: ShaveTheme.amber)
            }
            if let res = proc.result {
                Text(res.displayName)
                    .foregroundStyle(res == .bbs ? ShaveTheme.forestInk(scheme) : Color.secondary)
            }
            if proc.result != nil && proc.irritation != nil {
                Text("·").foregroundStyle(.tertiary)
            }
            if let irr = proc.irritation {
                Text(irr.displayName)
                    .foregroundStyle(irr == .painless ? Color.secondary
                                     : ShaveTheme.readableInk(ShaveTheme.irritationColor(irr), scheme: scheme))
            }
        }
        .font(.system(size: 12.5, weight: .medium))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let proc = store.parsedProcess(for: entry)
        let gearSlots = buildGearSlots()

        VStack(alignment: .leading, spacing: 15) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    dateLabel
                    if let intervalLabel { Text("· " + intervalLabel).font(.caption).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    statusLabels(proc)
                }
                VStack(alignment: .leading, spacing: 4) {
                    dateLabel
                    if let intervalLabel { Text(intervalLabel).font(.caption).foregroundStyle(.secondary) }
                    statusLabels(proc)
                }
            }

            if gearSlots.isEmpty {
                Text(L10n.t("未记录装备", "No gear recorded"))
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 0), spacing: 9, alignment: .leading),
                        GridItem(.flexible(minimum: 0), spacing: 9, alignment: .leading)
                    ],
                    alignment: .leading,
                    spacing: 14
                ) {
                    ForEach(gearSlots) { slot in
                        HStack(spacing: 6) {
                            if GearCardText.hasBrand(slot.brand) {
                                BrandAvatarView(brand: slot.brand, size: 21, maxWidth: 27, category: slot.category)
                                    .frame(width: 27)
                            } else {
                                GearSilhouetteShape(category: slot.category, razorType: nil, bladeType: nil)
                                    .fill(.secondary, style: FillStyle(eoFill: true))
                                    .frame(width: 27, height: 25)
                                    .accessibilityHidden(true)
                            }
                            Text(slot.shortName)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(slot.fullLabel)
                        .help(slot.fullLabel)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(isSelected ? ShaveTheme.accentSoft : ShaveTheme.cardBackground(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(isSelected ? ShaveTheme.accent.opacity(0.50) : ShaveTheme.cardBorder(scheme), lineWidth: isSelected ? 1.4 : 1)
        )
        .contentShape(Rectangle())
    }
}

private struct EntryDetailPane: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let entry: JournalEntry
    var onBackToList: (() -> Void)? = nil
    let onInspectGear: (GearItem) -> Void
    let onSelectHistoryEntry: (String) -> Void

    @State private var setupGridWidth: CGFloat = 600

    private let columnSpacing: CGFloat = 12

    private struct SetupTileEntry: Identifiable {
        let id: String
        let category: GearCategory
        let rawValue: String
    }

    /// 按「剃须刀/刀片、剃须刷/剃须皂、须前/须后、剃须碗」双列配对顺序编排本日装备
    private func buildPairedSetupTiles() -> [SetupTileEntry] {
        let fields = GearCatalogService.setupFields(in: entry, database: store.database)
        let fieldsByCategory = Dictionary(grouping: fields, by: \.category)
        let pairs: [(GearCategory, GearCategory?)] = [(.razor, .blade), (.brush, .soap), (.preShave, .afterShave), (.bowl, nil)]
        var tiles: [SetupTileEntry] = []
        for (left, right) in pairs {
            let leftFields = fieldsByCategory[left] ?? []
            let rightFields = right.flatMap { fieldsByCategory[$0] } ?? []
            for index in 0..<max(leftFields.count, rightFields.count) {
                for fields in [leftFields, rightFields] where fields.indices.contains(index) {
                    let field = fields[index]
                    tiles.append(SetupTileEntry(id: "\(field.category.rawValue)-\(index)", category: field.category, rawValue: field.rawValue))
                }
            }
        }
        return tiles
    }

    @State private var dropTarget = false

    private var dateContext: String {
        let weekday = entry.parsedDate?.formatted(.dateTime.weekday(.wide)
            .locale(Locale(identifier: L10n.isEnglish ? "en_US" : "zh_CN")))
        let gap = store.statisticsSnapshot.intervalByEntryID[entry.id]?.label(isEnglish: L10n.isEnglish)
        return [weekday, gap].compactMap { $0 }.joined(separator: "  ·  ")
    }

    private var addPhotos: some View {
        Button {
            let urls = PhotoInputHelper.pickMultiplePhotoURLs(title: L10n.t("选择 SOTD 照片", "Choose SOTD Photos"))
            guard !urls.isEmpty else { return }
            Task { await store.attachPhotos(payloads: urls.map { .fileURL($0) }, toEntry: entry.id) }
        } label: {
            Label(L10n.t("添加照片", "Add Photos"), systemImage: "photo.badge.plus")
        }
        .font(.system(size: 14, weight: .medium))
        .buttonStyle(.plain)
        .foregroundStyle(ShaveTheme.accent)
        .help(L10n.t("添加或拖入 SOTD 照片", "Add or drop SOTD photos"))
        .disabled(store.isReadOnlyProtected)
    }

    private var heading: some View {
        let date = Text("SOTD · \(entry.date)")
            .font(.system(size: 26, weight: .bold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        let context = Text(dateContext).font(.system(size: 14)).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                date.fixedSize()
                context.fixedSize()
                Spacer(minLength: 4)
                addPhotos.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                date
                HStack { context; Spacer(); addPhotos.fixedSize() }
            }
        }
    }

    @ViewBuilder
    private func overview(_ parsed: ParsedProcess) -> some View {
        let process = ShaveProcessSection(entry: entry, process: parsed)
        if store.entryPhotoHashes(for: entry.id).isEmpty {
            SectionCard(inset: 18) { process }
        } else {
            EntryOverviewLayout(spacing: columnSpacing) {
                EntryDetailPhotoCard(entry: entry).id(entry.id)
                SectionCard(inset: 14, fillsHeight: true) { process }
            }
        }
    }

    var body: some View {
        let proc = store.parsedProcess(for: entry)
        let setupTiles = buildPairedSetupTiles()
        let setupColumnCount = setupGridWidth >= 480 ? 2 : 1
        let setupColumns = Array(repeating: GridItem(.flexible(), spacing: columnSpacing), count: setupColumnCount)
        let tileEstimatedWidth = setupColumnCount == 2 ? (setupGridWidth - columnSpacing) * 0.5 : setupGridWidth
        let silhouetteSize: CGFloat = tileEstimatedWidth < 268 ? 52 : 70

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let onBackToList {
                    Button(action: onBackToList) {
                        Label(L10n.t("返回日记列表", "Back to Entries"), systemImage: "chevron.left")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                }

                VStack(spacing: 19) {
                    heading
                    overview(proc)
                }
                .contentShape(Rectangle())
                .overlay {
                    if dropTarget && !store.isReadOnlyProtected {
                        RoundedRectangle(cornerRadius: 15)
                            .strokeBorder(ShaveTheme.accent, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .onDrop(of: [.fileURL, .image], isTargeted: $dropTarget) { providers in
                    guard !store.isReadOnlyProtected else { return false }
                    return PhotoInputHelper.extractDroppedPayloads(from: providers) { [store, entryID = entry.id] payloads in
                        Task { @MainActor in
                            await store.attachPhotos(payloads: payloads, toEntry: entryID)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.t("本日装备", "Setup"))
                        .font(.system(size: 18, weight: .semibold))
                    if setupTiles.isEmpty {
                        Text(L10n.t("本篇未记录装备信息", "No gear recorded for this entry"))
                            .font(.system(size: 14.5))
                            .foregroundStyle(.secondary)
                    } else {
                        LazyVGrid(columns: setupColumns, spacing: columnSpacing) {
                            ForEach(setupTiles) { tile in
                                GearMiniTile(
                                    entryID: entry.id,
                                    category: tile.category,
                                    rawValue: tile.rawValue,
                                    silhouetteSize: silhouetteSize,
                                    onInspectGear: onInspectGear,
                                    onSelectHistoryEntry: onSelectHistoryEntry
                                )
                            }
                        }
                        .id(entry.id)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { setupGridWidth = $0 }
                    }
                }

                if !proc.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SectionCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.t("过程备注", "Notes"))
                                .font(.system(size: 17.5, weight: .semibold))
                            Text(proc.note)
                                .font(.system(size: 15.5))
                                .lineSpacing(4.5)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
        }
    }
}

private struct EntryOverviewLayout: Layout {
    let spacing: CGFloat
    private let wideThreshold: CGFloat = 560

    private func cardSizes(width: CGFloat, subviews: Subviews) -> (photo: CGSize, process: CGSize, sideBySide: Bool) {
        let sideBySide = width >= wideThreshold
        let cardWidth = sideBySide ? (width - spacing) / 2 : width
        let proposal = ProposedViewSize(width: cardWidth, height: nil)
        let photoHeight = subviews[0].sizeThatFits(proposal).height
        let processHeight = subviews[1].sizeThatFits(proposal).height
        let rowHeight = max(photoHeight, processHeight)
        return (
            CGSize(width: cardWidth, height: sideBySide ? rowHeight : photoHeight),
            CGSize(width: cardWidth, height: sideBySide ? rowHeight : processHeight),
            sideBySide
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? wideThreshold
        let cards = cardSizes(width: width, subviews: subviews)
        let height = cards.sideBySide ? cards.photo.height : cards.photo.height + spacing + cards.process.height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cards = cardSizes(width: bounds.width, subviews: subviews)
        let processOrigin = cards.sideBySide
            ? CGPoint(x: bounds.minX + cards.photo.width + spacing, y: bounds.minY)
            : CGPoint(x: bounds.minX, y: bounds.minY + cards.photo.height + spacing)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(cards.photo))
        subviews[1].place(at: processOrigin, anchor: .topLeading, proposal: ProposedViewSize(cards.process))
    }
}

private struct EntryDetailPhotoCard: View {
    @EnvironmentObject private var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let entry: JournalEntry

    @AppStorage("wsj.journal.showFullPhoto") private var showsFullComposition = false
    @State private var selectedHash: String?
    @State private var lightboxPresentation: PhotoLightboxPresentation?

    private let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)

    var body: some View {
        let photoSet = store.entryPhotoSet(for: entry.id)
        let hashes = photoSet.orderedActiveHashes
        let index = selectedHash.flatMap { hashes.firstIndex(of: $0) } ?? 0

        shape.fill(ShaveTheme.cardBackground(scheme))
            .frame(minHeight: 190, maxHeight: .infinity)
            .overlay {
                if !hashes.isEmpty {
                    photo(hashes: hashes, index: index, cover: photoSet.effectiveCover)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if hashes.count > 1 {
                    nextPhotoButton(hashes: hashes, index: index)
                        .padding(11)
                }
            }
            .clipShape(shape)
            .sheet(item: $lightboxPresentation) { presentation in
                PhotoLightboxView(presentation: presentation)
                    .environmentObject(store)
            }
    }

    private func photo(hashes: [String], index: Int, cover: String?) -> some View {
        StoredPhotoThumbnailLoader(hash: hashes[index], pixels: 1280) { state in
            switch state {
            case .loading:
                ProgressView().controlSize(.small)
            case .ready(let image):
                Button {
                    lightboxPresentation = PhotoLightboxPresentation(
                        items: hashes.map { LightboxPhotoItem(id: $0, source: .stored(hash: $0), isCover: $0 == cover) },
                        initialIndex: index,
                        title: "SOTD · \(entry.date)"
                    )
                } label: {
                    photoPreview(image)
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击打开灯箱查看大图", "Open in Lightbox"))
                .accessibilityLabel(L10n.t("查看第 \(index + 1) 张照片", "View photo \(index + 1)"))
                .overlay(alignment: .bottomLeading) {
                    compositionButton.padding(11)
                }
            case .pendingSync:
                PendingSyncPhotoTile()
            }
        }
    }

    private func photoPreview(_ image: CGImage) -> some View {
        let picture = Image(decorative: image, scale: 1).resizable().interpolation(.high)
        return GeometryReader { geo in
            let size = geo.size
            let mismatch = abs(CGFloat(image.width) / CGFloat(image.height) - size.width / max(1, size.height)) > 0.02
            if showsFullComposition {
                ZStack {
                    if mismatch {
                        picture
                            .scaledToFill()
                            .frame(width: size.width, height: size.height)
                            .clipped()
                            .scaleEffect(1.12)
                            .blur(radius: 22)
                            .overlay(Color.black.opacity(scheme == .dark ? 0.30 : 0.14))
                    }
                    picture
                        .scaledToFit()
                        .frame(width: size.width, height: size.height)
                }
                .frame(width: size.width, height: size.height)
                .clipped()
            } else {
                picture
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .clipped()
            }
        }
    }

    private var compositionButton: some View {
        let action = showsFullComposition ? L10n.t("铺满照片", "Fill Card") : L10n.t("查看完整构图", "Show Whole Photo")
        return Button {
            showsFullComposition.toggle()
        } label: {
            Image(systemName: showsFullComposition ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.black.opacity(0.65), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(action)
        .accessibilityLabel(action)
        .accessibilityValue(showsFullComposition ? L10n.t("当前完整构图", "Showing Whole Photo") : L10n.t("当前铺满", "Filling Card"))
    }

    private func nextPhotoButton(hashes: [String], index: Int) -> some View {
        Button {
            selectedHash = hashes[(index + 1) % hashes.count]
        } label: {
            HStack(spacing: 5) {
                Text("\(index + 1)/\(hashes.count)").monospacedDigit()
                Image(systemName: "chevron.right")
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(.black.opacity(0.55), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.t("下一张照片", "Next Photo"))
        .accessibilityLabel(L10n.t("下一张照片", "Next Photo"))
        .accessibilityValue("\(index + 1)/\(hashes.count)")
    }
}

private struct GearMiniTile: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let entryID: String
    let category: GearCategory
    let rawValue: String
    var silhouetteSize: CGFloat = 60
    let onInspectGear: (GearItem) -> Void
    let onSelectHistoryEntry: (String) -> Void

    @State private var showsUsageHistory = false
    @State private var isHoveringCard = false
    @State private var isHoveringCount = false

    private var categoryLabel: some View {
        Text(category.singularName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
            .fixedSize()
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func usageBadges(
        singleBladeUse: Int?,
        ordinal: Int?,
        catalogItem: GearItem?,
        usageHistory: [GearUse]
    ) -> some View {
        // Blade cards show the stored uses of this individual blade only.
        // The pill can still open the existing model usage history.
        if let displayCount = category == .blade ? singleBladeUse : ordinal {
            let pillText = L10n.gearUseOrdinal(displayCount)

            if let item = catalogItem, !usageHistory.isEmpty {
                Button {
                    showsUsageHistory.toggle()
                } label: {
                    TagPill(
                        text: pillText,
                        color: ShaveTheme.accent,
                        neutral: !isHoveringCount && !showsUsageHistory
                    )
                    .fixedSize()
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringCount = $0 }
                .help(L10n.t("点击查看该装备的历史使用记录（共 \(usageHistory.count) 次）", "Click to view usage history (\(usageHistory.count) uses)"))
                .popover(isPresented: $showsUsageHistory, arrowEdge: .top) {
                    GearUsageHistoryPopover(
                        title: L10n.t("使用历史", "Usage History"),
                        subtitle: item.canonicalDisplayName,
                        history: usageHistory,
                        onSelect: { targetEntryID in
                            showsUsageHistory = false
                            onSelectHistoryEntry(targetEntryID)
                        }
                    ) { use in
                        HStack(spacing: 8) {
                            Text(L10n.gearUseDate(use.date))
                                .fontWeight(use.entryID == entryID ? .semibold : .regular)
                                .foregroundStyle(use.entryID == entryID ? ShaveTheme.accent : .primary)
                            if use.entryID == entryID {
                                TagPill(text: L10n.t("本篇", "Current"), color: ShaveTheme.accent)
                            }
                            Spacer(minLength: 4)
                            Text(L10n.gearUseOrdinal(use.ordinal))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                TagPill(text: pillText, neutral: true)
                    .fixedSize()
                    .allowsHitTesting(false)
            }
        }
    }

    var body: some View {
        let (_, ov) = store.resolveGear(category: category, rawValue: rawValue)
        let identity = GearIdentity(category: category, override: ov)
        let catalogItem = store.catalogSnapshot.item(for: identity)
        let usageHistory = catalogItem.map { store.catalogSnapshot.usageHistory(for: $0) } ?? []
        let ordinal = store.catalogSnapshot.usageOrdinal(entryID: entryID, identity: identity)
        let singleBladeUse = category == .blade ? GearKnowledgeBase.parseBladeUsage(rawValue).useCount : nil
        let specTags = GearCardText.journalSpecs(category: category, gear: ov)
        let model = catalogItem.map { store.catalogSnapshot.modelLabel(for: $0, showingSpecs: true) } ?? ov.displayModel
        let brand = GearCardText.hasBrand(ov.brand) ? GearCardText.brandLabel(brand: ov.brand, model: model) : nil
        let title = Text(model)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        let knotSize = category == .brush ? ov.knotSize : nil
        let resolvedRazorType = category == .razor
            ? (ov.razorType ?? GearKnowledgeBase.inferRazorType(from: ov.name))
            : nil
        let resolvedBladeType = category == .blade
            ? (ov.bladeType ?? GearKnowledgeBase.inferBladeType(from: ov.name))
            : nil

        // 热区彻底隔离：卡片点击按钮置于 .background 兄弟层，前景静态内容禁用 hit-testing 透传点击，
        // 仅次数胶囊 Button 在前景独立响应，彻底消除嵌套手势误触。
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 5) {
                categoryLabel
                Spacer(minLength: 4)
                usageBadges(singleBladeUse: singleBladeUse, ordinal: ordinal, catalogItem: catalogItem, usageHistory: usageHistory)
            }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 5) {
                    if let brand {
                        Text(brand)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    title
                    if category == .brush, let handleBrand = ov.handleBrand, !handleBrand.isEmpty {
                        Text(L10n.handleTag(handleBrand)).font(.system(size: 12.5)).foregroundStyle(.secondary)
                    }
                    let specs = ([knotSize].compactMap { $0 } + specTags).filter { !$0.isEmpty }
                    if !specs.isEmpty {
                        Text(specs.joined(separator: "  ·  "))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                GearSilhouetteView(category: category, razorType: resolvedRazorType,
                                   bladeType: resolvedBladeType, size: silhouetteSize)
            }
            .allowsHitTesting(false)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 137, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(ShaveTheme.cardBackground(scheme))
                if let item = catalogItem {
                    Button {
                        guard !showsUsageHistory, !isHoveringCount else { return }
                        onInspectGear(item)
                    } label: {
                        Color.clear
                            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ov.canonicalDisplayName)
                    .help(L10n.t("\(ov.canonicalDisplayName)（点击查看装备详情）", "\(ov.canonicalDisplayName) (Click to view gear details)"))
                } else {
                    Color.clear
                        .help(ov.canonicalDisplayName)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(
                    (isHoveringCard && catalogItem != nil) ? ShaveTheme.accent.opacity(0.45) : ShaveTheme.cardBorder(scheme),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .onHover { hovering in
            isHoveringCard = hovering
            if !hovering {
                isHoveringCount = false
            }
        }
    }
}

struct ShaveProcessSection: View {
    @Environment(\.colorScheme) private var scheme

    let entry: JournalEntry
    let process: ParsedProcess

    struct Preparation: Identifiable {
        let title: String
        let value: String
        let icon: String
        var id: String { title }
    }

    var preparation: [Preparation] {
        // 详情只显示明确填写的热敷，不从旧版备注推断。
        let showsHotTowel = entry.fieldValue(for: "是否热敷") == "是"
        let method = entry.pureLatheringMethod
        let lather = L10n.latheringDisplay(method)
        return [
            Preparation(title: L10n.t("取皂", "Loading"), value: L10n.loadingDisplay(entry.loadingMethod), icon: "hand.draw"),
            Preparation(title: L10n.t("起泡", "Lather"), value: lather,
                        icon: method == LatheringMethod.bowl.rawValue ? GearCategory.bowl.icon : "bubbles.and.sparkles"),
            Preparation(title: L10n.t("浴后", "Post-Shower"), value: localizedFlag(entry.afterShower), icon: "shower"),
            Preparation(title: L10n.t("明矾", "Alum"), value: localizedFlag(entry.alum), icon: "diamond"),
            Preparation(title: L10n.t("热敷", "Hot Towel"), value: showsHotTowel ? L10n.t("是", "Yes") : "",
                        icon: "thermometer.medium")
        ].filter { !$0.value.isEmpty }
    }

    var body: some View {
        let details = preparation
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(L10n.t("剃须流程", "Shave Process"))
                    .font(.system(size: 17, weight: .semibold))
                Spacer(minLength: 0)
                if process.result != nil || process.irritation != nil {
                    HStack(spacing: 7) {
                        if let result = process.result {
                            Text(result.displayName).fontWeight(.semibold)
                                .foregroundStyle(result == .bbs ? ShaveTheme.forestInk(scheme) : Color.primary)
                                .help(result.fullDescription)
                        }
                        if let feel = process.irritation {
                            Text(feel.displayName)
                                .foregroundStyle(ShaveTheme.readableInk(ShaveTheme.irritationColor(feel), scheme: scheme))
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(resultTint.opacity(0.11), in: Capsule())
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                }
            }
            if !process.passes.isEmpty {
                FlowLayout(spacing: 10, lineSpacing: 8) {
                    ForEach(Array(process.passes.enumerated()), id: \.offset) { index, step in
                        HStack(spacing: 8) {
                            Image(systemName: passIcon(step.pass))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ShaveTheme.readableInk(ShaveTheme.accent, scheme: scheme))
                                .frame(width: 24, height: 24)
                                .background(ShaveTheme.accentSoft, in: Circle())
                                .accessibilityHidden(true)
                            Text(step.pass.displayName)
                            if !step.setting.isEmpty {
                                Text(L10n.t("\(step.setting) 档", "Setting \(step.setting)"))
                                    .foregroundStyle(.secondary)
                            }
                            if index + 1 < process.passes.count {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 5)
                            }
                        }
                        .font(.system(size: 14.5, weight: .medium))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !details.isEmpty {
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 13) {
                        ForEach(details) { detail in
                            if detail.id != details.first?.id { Divider().frame(height: 20) }
                            HStack(spacing: 7) {
                                Image(systemName: detail.icon).accessibilityHidden(true)
                                Text(detail.title)
                                Text(detail.value).foregroundStyle(.primary).fontWeight(.medium)
                            }
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 10)], spacing: 10) {
                        ForEach(details) { detail in
                            HStack(spacing: 8) {
                                Image(systemName: detail.icon).frame(width: 17).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(detail.title).font(.system(size: 12))
                                    Text(detail.value).font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            } else if process.passes.isEmpty && process.result == nil && process.irritation == nil {
                Text(L10n.t("本篇未记录剃须流程", "No shave process recorded"))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
    }

    private var resultTint: Color {
        if let level = process.irritation { return ShaveTheme.irritationColor(level) }
        return process.result == .bbs ? ShaveTheme.forest : .secondary
    }

    private func passIcon(_ pass: ShavePassType) -> String {
        switch pass {
        case .wtg: return "arrow.down"
        case .xtg: return "arrow.right"
        case .atg: return "arrow.up"
        case .pickup: return "plus"
        }
    }

    private func localizedFlag(_ value: String) -> String {
        switch value {
        case "是": return L10n.t("是", "Yes")
        case "否": return L10n.t("否", "No")
        default: return value
        }
    }
}
