import SwiftUI
import AppKit
import Accelerate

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
    @State private var editingEntry: JournalEntry? = nil
    @State private var sharingEntry: JournalEntry? = nil
    @State private var inspectingGearItem: GearItem? = nil
    @State private var entryToDelete: JournalEntry? = nil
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

    private var filteredEntries: [JournalEntry] {
        filters.apply(to: store.database.entries, snapshot: store.statisticsSnapshot)
    }

    private var activeEntry: JournalEntry? {
        if let id = selectedEntryID, let match = filteredEntries.first(where: { $0.id == id }) {
            return match
        }
        return filteredEntries.first
    }

    private var resultTitle: String { L10n.t("效果", "Result") }
    private var comfortTitle: String { L10n.t("肤感", "Comfort") }
    private var intervalTitle: String { L10n.t("间隔", "Interval") }

    @ViewBuilder private var resultOptions: some View {
        Button(L10n.t("全部效果", "All Results")) { filters.result = nil }
        Divider()
        ForEach(ShaveResult.allCases) { value in
            Button(value.displayName) { filters.result = value }
        }
    }

    @ViewBuilder private var comfortOptions: some View {
        Button(L10n.t("全部肤感", "All Comfort")) { filters.irritation = nil }
        Divider()
        ForEach(IrritationLevel.allCases) { value in
            Button(value.displayName) { filters.irritation = value }
        }
    }

    @ViewBuilder private var intervalOptions: some View {
        Button(L10n.t("全部间隔", "All Intervals")) { filters.interval = nil }
        Divider()
        ForEach(ShaveIntervalBucket.allCases, id: \.self) { bucket in
            Button(bucket.label(isEnglish: L10n.isEnglish)) { filters.interval = bucket }
        }
    }

    private func filterMenu<Options: View>(_ title: String, active: Bool,
                                           @ViewBuilder options: () -> Options) -> some View {
        Menu(content: options) {
            Text(title)
                .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(active ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme), in: Capsule())
                .foregroundStyle(active ? ShaveTheme.accent : .primary)
        }
        .menuStyle(.borderlessButton)
    }

    @ViewBuilder
    private var listPane: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14.5))
                            .foregroundStyle(.secondary)
                        TextField(L10n.t("搜索日期、器材或过程...", "Search date, gear, notes..."), text: $filters.searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14.5))
                        if !filters.searchText.isEmpty {
                            Button { filters.searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(ShaveTheme.cardBackground(scheme))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1)
                    )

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
                            .frame(width: 38, height: 36)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(showCalendarPopover ? ShaveTheme.accentSoft : ShaveTheme.cardBackground(scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(showCalendarPopover ? ShaveTheme.accent.opacity(0.45) : ShaveTheme.cardBorder(scheme), lineWidth: 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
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

                HStack(spacing: 7) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            filterMenu(filters.result?.displayName ?? resultTitle, active: filters.result != nil) { resultOptions }
                            filterMenu(filters.irritation?.displayName ?? comfortTitle, active: filters.irritation != nil) { comfortOptions }
                            filterMenu(filters.interval?.label(isEnglish: L10n.isEnglish) ?? intervalTitle, active: filters.interval != nil) { intervalOptions }
                        }
                        .fixedSize()
                        Menu {
                            Menu(resultTitle) { resultOptions }
                            Menu(comfortTitle) { comfortOptions }
                            Menu(intervalTitle) { intervalOptions }
                        } label: {
                            HStack(spacing: 4) {
                                Label(L10n.t("筛选", "Filters"), systemImage: "line.3.horizontal.decrease")
                                if filters.isActive {
                                    Text(String(filters.activeCount)).monospacedDigit()
                                        .padding(.horizontal, 5).background(ShaveTheme.accentSoft, in: Capsule())
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }

                    if filters.isActive {
                        Button {
                            filters = JournalFilters()
                        } label: {
                            Text(L10n.t("清除", "Clear"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(ShaveTheme.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()
                    Text(L10n.t("\(filteredEntries.count) 篇", "\(filteredEntries.count)"))
                        .font(.system(size: 13.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)

            Divider()

            if filteredEntries.isEmpty {
                VStack {
                    Spacer(minLength: 0)
                    ContentUnavailableView(
                        store.database.entries.isEmpty
                            ? L10n.t("还没有湿剃日记", "No Shave Entries")
                            : L10n.t("无匹配记录", "No Matching Entries"),
                        systemImage: "book.closed",
                        description: Text(
                            store.database.entries.isEmpty
                                ? L10n.t("点击右上角「记一次 SOTD」开始记录", "Click New SOTD to log your first shave")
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
                            ForEach(filteredEntries) { entry in
                                EntryRowCard(
                                    entry: entry,
                                    isSelected: !usesCompactSingleColumn && activeEntry?.id == entry.id
                                )
                                .id(entry.id)
                                .onTapGesture(count: 2) {
                                    selectedEntryID = entry.id
                                    if usesCompactSingleColumn { compactShowingDetail = true }
                                    editingEntry = entry
                                }
                                .onTapGesture(count: 1) {
                                    selectedEntryID = entry.id
                                    if usesCompactSingleColumn { compactShowingDetail = true }
                                }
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
                        }
                        .padding(11)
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

    @ViewBuilder
    private func detailPane(showBackButton: Bool) -> some View {
        if let entry = activeEntry {
            EntryDetailPane(
                entry: entry,
                onBackToList: showBackButton ? { compactShowingDetail = false } : nil,
                onCopySOTD: { format in copySOTD(entry, format: format) },
                onOpenShareCard: { sharingEntry = entry },
                onEdit: { editingEntry = entry },
                onDelete: { entryToDelete = entry },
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

    var body: some View {
        let _ = store.language
        Group {
            if usesCompactSingleColumn {
                if compactShowingDetail && activeEntry != nil {
                    detailPane(showBackButton: true)
                } else {
                    listPane
                }
            } else {
                HSplitView {
                    listPane
                        .frame(minWidth: 250, idealWidth: 315, maxWidth: 400, maxHeight: .infinity, alignment: .top)

                    detailPane(showBackButton: false)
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
            Text(L10n.t("删除后仅从本地日记移除，不影响 Apple 备忘录原件。", "This removes the entry locally without affecting Apple Notes."))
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
            visibleEntries: filteredEntries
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
            let isGenericBrand = ov.brand.isEmpty || ov.brand == "品牌未注明" || ov.brand == "无品牌" || ov.brand == "仿刀"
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
            .font(.system(size: 13.5, weight: .medium, design: .rounded))
            .foregroundStyle(isSelected ? ShaveTheme.accent.opacity(0.92) : .secondary)
            .fixedSize()
    }

    private func statusLabels(_ proc: ParsedProcess) -> some View {
        HStack(spacing: 4) {
            if entry.hasSyncConflict == true {
                TagPill(text: L10n.t("同步冲突", "Conflict"), color: ShaveTheme.crimson)
            } else if entry.suspectedDuplicate == true {
                TagPill(text: L10n.t("疑似重复", "Dup?"), color: ShaveTheme.amber)
            }
            if let irr = proc.irritation {
                TagPill(text: irr.displayName, color: ShaveTheme.irritationColor(irr))
            }
            if let res = proc.result {
                TagPill(text: res.displayName, color: ShaveTheme.forest, filled: res == .bbs)
            }
        }
    }

    var body: some View {
        let proc = store.parsedProcess(for: entry)
        let gearSlots = buildGearSlots()

        VStack(alignment: .leading, spacing: 11) {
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
                    spacing: 10
                ) {
                    ForEach(gearSlots) { slot in
                        HStack(spacing: 7.5) {
                            BrandAvatarView(brand: slot.brand, size: 28, maxWidth: 35, category: slot.category)
                            Text(slot.shortName)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(slot.fullLabel)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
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
    let onCopySOTD: (SOTDTextExportFormat) -> Void
    let onOpenShareCard: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onInspectGear: (GearItem) -> Void
    let onSelectHistoryEntry: (String) -> Void

    @State private var setupGridWidth: CGFloat = 600
    @State private var detailContentWidth: CGFloat = 0
    @State private var lightboxPresentation: PhotoLightboxPresentation? = nil

    private let columnSpacing: CGFloat = 12
    private let overviewInset: CGFloat = 14
    private let photoRailWidth: CGFloat = 42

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

    @ViewBuilder
    private var detailActionButtons: some View {
        HStack(spacing: 7) {
            Menu {
                ForEach(SOTDTextExportFormat.allCases) { format in
                    Button(format.menuTitle) {
                        onCopySOTD(format)
                    }
                }
            } label: {
                Label(L10n.t("复制", "Copy"), systemImage: "doc.on.doc")
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
            }
            .menuStyle(.borderedButton)
            .fixedSize()
            .help(L10n.t("选择 4 种文案格式复制（默认省略个人备注）", "Copy SOTD text in 4 formats (omits personal notes by default)"))

            Button(action: onOpenShareCard) {
                Label(L10n.t("生成分享图", "Share Card"), systemImage: "photo.artframe")
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .help(L10n.t("预览并导出杂志风 SOTD 分享图", "Preview and export magazine-style SOTD share card"))

            Button(action: onEdit) {
                Label(L10n.t("编辑", "Edit"), systemImage: "pencil")
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .disabled(store.isReadOnlyProtected)

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .fixedSize()
            .disabled(store.isReadOnlyProtected)
            .help(L10n.t("删除", "Delete"))
        }
    }

    @ViewBuilder
    private func entryOverview(photoSet: PhotoSet, process: ParsedProcess) -> some View {
        let hashes = photoSet.orderedActiveHashes
        let flow = ShaveProcessSection(entry: entry, process: process)
        let wide = detailContentWidth >= 560
        let twoColumns = wide && !hashes.isEmpty && flow.hasContent
        let cardWidth = twoColumns ? (detailContentWidth - columnSpacing) / 2 : detailContentWidth
        let layout = twoColumns
            ? AnyLayout(HStackLayout(alignment: .top, spacing: columnSpacing))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: columnSpacing))

        if !hashes.isEmpty || flow.hasContent {
            layout {
                if !hashes.isEmpty {
                    SectionCard(inset: overviewInset, fillsHeight: twoColumns) {
                        photoStrip(hashes: hashes, cover: photoSet.effectiveCover,
                                   width: cardWidth - overviewInset * 2, heightLimit: wide ? 162 : 145)
                    }
                    .frame(width: twoColumns ? cardWidth : nil)
                }
                if flow.hasContent {
                    SectionCard(inset: overviewInset, fillsHeight: twoColumns) { flow }
                        .frame(width: twoColumns ? cardWidth : nil)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func photoStrip(hashes: [String], cover: String?, width: CGFloat, heightLimit: CGFloat) -> some View {
        let railSpacing: CGFloat = 8
        let availableWidth = max(1, width - (hashes.count > 1 ? photoRailWidth + railSpacing : 0))
        let previewWidth = min(availableWidth, heightLimit * 16 / 10)
        let previewHeight = previewWidth * 10 / 16
        let visibleCount = hashes.count > 4 ? 2 : min(3, hashes.count - 1)
        let railCount = CGFloat(visibleCount + (hashes.count > 4 ? 1 : 0))
        let railSize = min(photoRailWidth, max(1, (previewHeight + 6) / max(1, railCount) - 6))

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L10n.t("照片", "Photos"))
                    .font(.system(size: 15, weight: .semibold))
                if hashes.count > 1 {
                    TagPill(text: "\(hashes.count)", neutral: true)
                        .fixedSize()
                }
            }
            .frame(height: 23, alignment: .leading)

            HStack(spacing: railSpacing) {
                photoTile(hashes: hashes, index: 0, cover: cover, width: previewWidth, height: previewHeight, isPreview: true)
                if hashes.count > 1 {
                    VStack(spacing: 6) {
                        ForEach(1..<(visibleCount + 1), id: \.self) { index in
                            photoTile(hashes: hashes, index: index, cover: cover,
                                      width: railSize, height: railSize, isPreview: false)
                        }
                        if hashes.count > 4 {
                            Button {
                                openEntryPhoto(hashes: hashes, cover: cover, index: visibleCount + 1)
                            } label: {
                                Text("+\(hashes.count - visibleCount - 1)")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: railSize, height: railSize)
                                    .background(ShaveTheme.subtleSurface(scheme), in: RoundedRectangle(cornerRadius: 7))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 7)
                                            .strokeBorder(ShaveTheme.cardBorder(scheme))
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.t("查看其余照片", "View more photos"))
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func photoTile(
        hashes: [String], index: Int, cover: String?, width: CGFloat, height: CGFloat, isPreview: Bool
    ) -> some View {
        let hash = hashes[index]
        return StoredPhotoThumbnailLoader(hash: hash, pixels: isPreview ? 768 : 128) { state in
            switch state {
            case .loading:
                ProgressView()
                    .controlSize(.small)
                    .frame(width: width, height: height)
                    .background(ShaveTheme.subtleSurface(scheme), in: RoundedRectangle(cornerRadius: 10))
            case .ready(let image):
                Button {
                    openEntryPhoto(hashes: hashes, cover: cover, index: index)
                } label: {
                    EntryDetailPhotoPreview(image: image, width: width, height: height,
                                            fitsComposition: isPreview, showsCover: hashes.count > 1 && hash == cover)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("查看第 \(index + 1) 张照片", "View photo \(index + 1)"))
                .help(L10n.t("点击打开灯箱查看大图", "Open in Lightbox"))
            case .pendingSync:
                if isPreview {
                    PendingSyncPhotoTile(width: width, height: height)
                } else {
                    Button {
                        openEntryPhoto(hashes: hashes, cover: cover, index: index)
                    } label: {
                        Image(systemName: "icloud.and.arrow.down")
                            .foregroundStyle(ShaveTheme.amber)
                            .frame(width: width, height: height)
                            .background(ShaveTheme.subtleSurface(scheme), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("第 \(index + 1) 张照片待同步", "Photo \(index + 1) pending sync"))
                }
            }
        }
    }

    private func openEntryPhoto(hashes: [String], cover: String?, index: Int) {
        lightboxPresentation = PhotoLightboxPresentation(
            items: hashes.map { LightboxPhotoItem(id: $0, source: .stored(hash: $0), isCover: $0 == cover) },
            initialIndex: index,
            title: "SOTD · \(entry.date)"
        )
    }

    var body: some View {
        let proc = store.parsedProcess(for: entry)
        let photoSet = store.entryPhotoSet(for: entry.id)
        let setupTiles = buildPairedSetupTiles()
        let setupColumnCount = setupGridWidth >= 480 ? 2 : 1
        let setupColumns = Array(repeating: GridItem(.flexible(), spacing: columnSpacing), count: setupColumnCount)
        let tileEstimatedWidth = setupColumnCount == 2 ? (setupGridWidth - columnSpacing) * 0.5 : setupGridWidth
        let isNarrowTile = tileEstimatedWidth < 310
        let silhouetteSize: CGFloat = tileEstimatedWidth < 290 ? 48 : 60

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let onBackToList {
                    Button(action: onBackToList) {
                        Label(L10n.t("返回日记列表", "Back to Entries"), systemImage: "chevron.left")
                            .font(.system(size: 14, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                }

                // 窄窗时日期和操作分行，按钮保留完整文案。
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 10) {
                        Text("SOTD · \(entry.date)")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .fixedSize()
                        Spacer(minLength: 8)
                        detailActionButtons
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("SOTD · \(entry.date)")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        detailActionButtons
                    }
                }

                entryOverview(photoSet: photoSet, process: proc)

                // 器材组合双列配对网格（窄窗自动回退单列）
                SectionCard {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(L10n.t("本日装备", "Setup"))
                            .font(.system(size: 17.5, weight: .semibold))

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
                                        isNarrowTile: isNarrowTile,
                                        onInspectGear: onInspectGear,
                                        onSelectHistoryEntry: onSelectHistoryEntry
                                    )
                                }
                            }
                            .background(
                                GeometryReader { geo in
                                    Color.clear
                                        .onAppear { setupGridWidth = geo.size.width }
                                        .onChange(of: geo.size.width) { _, newWidth in
                                            setupGridWidth = newWidth
                                        }
                                }
                            )
                        }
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
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailContentWidth = $0 }
            .padding(22)
        }
        .sheet(item: $lightboxPresentation) { presentation in
            PhotoLightboxView(presentation: presentation)
                .environmentObject(store)
        }
    }
}

private struct EntryDetailPhotoPreview: View {
    @Environment(\.colorScheme) private var scheme
    @State private var isHovered = false

    private static let backdropCache: NSCache<CGImage, CGImage> = {
        let cache = NSCache<CGImage, CGImage>()
        cache.countLimit = 16
        return cache
    }()

    let image: CGImage
    let width: CGFloat
    let height: CGFloat
    let fitsComposition: Bool
    let showsCover: Bool

    var body: some View {
        let photo = Image(decorative: image, scale: 1).resizable().interpolation(.high)
        let shape = RoundedRectangle(cornerRadius: fitsComposition ? 10 : 7)

        Color.clear
            .frame(width: width, height: height)
            .overlay {
                if fitsComposition {
                    ZStack {
                        Image(decorative: blurredBackdrop(), scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(width: width, height: height)
                            .clipped()
                            .saturation(0.60)
                            .overlay(scheme == .dark ? Color.black.opacity(0.40) : Color.white.opacity(0.24))
                        photo.scaledToFit().frame(width: width, height: height)
                    }
                } else {
                    photo.scaledToFill()
                }
            }
            .clipShape(shape)
            .overlay(alignment: .topLeading) {
                if showsCover {
                    Label(L10n.t("主图", "Cover"), systemImage: "star.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.57), in: Capsule())
                        .padding(6)
                }
            }
            .overlay {
                shape.strokeBorder(isHovered ? ShaveTheme.accent : ShaveTheme.cardBorder(scheme),
                                   lineWidth: isHovered ? 1.5 : 1)
            }
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }

    private func blurredBackdrop() -> CGImage {
        if let cached = Self.backdropCache.object(forKey: image) { return cached }

        // Process a small copy so the backdrop stays soft at any preview size.
        let factor = min(1, 64.0 / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * factor).rounded()))
        let height = max(1, Int((Double(image.height) * factor).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue),
              let pixels = canvas.data else { return image }
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var source = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                   rowBytes: canvas.bytesPerRow)
        let kernelWidth = UInt32(min(29, ((width - 1) / 2) * 2 + 1))
        let kernelHeight = UInt32(min(29, ((height - 1) / 2) * 2 + 1))
        var storage = [UInt8](repeating: 0, count: canvas.bytesPerRow * height)
        storage.withUnsafeMutableBytes { buffer in
            guard let data = buffer.baseAddress else { return }
            var destination = vImage_Buffer(data: data, height: source.height, width: source.width, rowBytes: source.rowBytes)
            let status = vImageTentConvolve_ARGB8888(&source, &destination, nil, 0, 0, kernelHeight, kernelWidth, nil,
                                                    vImage_Flags(kvImageEdgeExtend))
            if status == kvImageNoError { pixels.copyMemory(from: data, byteCount: buffer.count) }
        }
        let preview = canvas.makeImage() ?? image
        Self.backdropCache.setObject(preview, forKey: image)
        return preview
    }
}

private struct GearMiniTile: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let entryID: String
    let category: GearCategory
    let rawValue: String
    var silhouetteSize: CGFloat = 60
    var isNarrowTile: Bool = false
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
        if let use = singleBladeUse {
            TagPill(
                text: L10n.t("单片第 \(use) 次", "This blade: \(L10n.gearUseOrdinal(use))"),
                color: ShaveTheme.accent
            )
            .fixedSize()
            .allowsHitTesting(false)
        }
        if let ordinal {
            let pillText = category == .blade
                ? L10n.t("型号累计第 \(ordinal) 次", "Model: \(L10n.gearUseOrdinal(ordinal))")
                : L10n.gearUseOrdinal(ordinal)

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
        let specTags = GearSpecFormatter.specTags(category: category, override: ov, includeSampleTag: true)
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
            if singleBladeUse != nil && isNarrowTile {
                VStack(alignment: .leading, spacing: 5) {
                    categoryLabel
                    FlowLayout(spacing: 5, lineSpacing: 5) {
                        usageBadges(singleBladeUse: singleBladeUse, ordinal: ordinal, catalogItem: catalogItem, usageHistory: usageHistory)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 5) {
                    categoryLabel
                    Spacer(minLength: 4)
                    usageBadges(singleBladeUse: singleBladeUse, ordinal: ordinal, catalogItem: catalogItem, usageHistory: usageHistory)
                }
            }

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        BrandAvatarView(brand: ov.brand, size: 30, maxWidth: 40, category: category, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.brandDisplay(ov.brand))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if category == .brush, let handleBrand = ov.handleBrand, !handleBrand.isEmpty {
                                Text(L10n.handleTag(handleBrand))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    Text(ov.displayModel)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                GearSilhouetteView(
                    category: category,
                    razorType: resolvedRazorType,
                    bladeType: resolvedBladeType,
                    size: silhouetteSize
                )
            }
            .allowsHitTesting(false)

            if !specTags.isEmpty || knotSize?.isEmpty == false {
                FlowLayout(spacing: 5, lineSpacing: 5) {
                    if let knotSize, !knotSize.isEmpty {
                        TagPill(text: knotSize, color: ShaveTheme.accent)
                    }
                    ForEach(Array(specTags.enumerated()), id: \.offset) { _, tag in
                        TagPill(text: tag, neutral: true)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 102, maxHeight: .infinity, alignment: .topLeading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ShaveTheme.subtleSurface(scheme))
                if let item = catalogItem {
                    Button {
                        guard !showsUsageHistory, !isHoveringCount else { return }
                        onInspectGear(item)
                    } label: {
                        Color.clear
                            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    (isHoveringCard && catalogItem != nil) ? ShaveTheme.accent.opacity(0.45) : Color.clear,
                    lineWidth: 1.2
                )
                .allowsHitTesting(false)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in
            isHoveringCard = hovering
            if !hovering {
                isHoveringCount = false
            }
        }
    }
}

private struct ShaveProcessSection: View {
    @Environment(\.colorScheme) private var scheme

    let entry: JournalEntry
    let process: ParsedProcess

    private struct Preparation: Identifiable {
        let title: String
        let value: String
        let icon: String
        var id: String { title }
    }

    private var preparation: [Preparation] {
        let towel = entry.fieldValue(for: "是否热敷")
        let method = entry.pureLatheringMethod
        let lather = L10n.latheringDisplay(method)
        let bowl = method == LatheringMethod.bowl.rawValue ? entry.bowl : ""
        return [
            Preparation(title: L10n.t("取皂", "Loading"), value: L10n.loadingDisplay(entry.loadingMethod), icon: "hand.draw"),
            Preparation(title: L10n.t("起泡", "Lather"), value: bowl.isEmpty ? lather : "\(lather) · \(bowl)",
                        icon: method == LatheringMethod.bowl.rawValue ? GearCategory.bowl.icon : "bubbles.and.sparkles"),
            Preparation(title: L10n.t("浴后", "Post-Shower"), value: localizedFlag(entry.afterShower), icon: "shower"),
            Preparation(title: L10n.t("明矾", "Alum"), value: localizedFlag(entry.alum), icon: "diamond"),
            Preparation(title: L10n.t("热敷", "Hot Towel"), value: localizedFlag(towel.isEmpty && entry.hotTowel ? "是" : towel),
                        icon: "thermometer.medium")
        ].filter { !$0.value.isEmpty }
    }

    private var hasSummary: Bool {
        !process.passes.isEmpty || process.result != nil || process.irritation != nil
    }

    var hasContent: Bool { hasSummary || !preparation.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t("剃须流程", "Shave Process"))
                .font(.system(size: 15, weight: .semibold))
                .frame(height: 23, alignment: .leading)

            if hasSummary {
                summary
            }

            let details = preparation
            if !details.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 6), count: 2), spacing: 6) {
                    ForEach(details) { detail in
                        preparationTile(detail)
                    }
                }
            }
        }
    }

    private var summary: some View {
        FlowLayout(spacing: 5, lineSpacing: 5) {
            ForEach(Array(process.passes.enumerated()), id: \.offset) { _, step in
                let setting = step.setting.isEmpty ? "" : L10n.t("\(step.setting) 档", "Setting \(step.setting)")
                summaryPill(title: step.pass.displayName, detail: setting)
            }
            if process.result != nil || process.irritation != nil {
                summaryPill(title: process.result?.displayName ?? "", detail: process.irritation?.displayName ?? "",
                            highlight: process.result == .bbs, help: process.result?.fullDescription)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ShaveTheme.subtleSurface(scheme), in: RoundedRectangle(cornerRadius: 9))
    }

    private func summaryPill(title: String, detail: String, highlight: Bool = false, help: String? = nil) -> some View {
        HStack(spacing: 4) {
            if !title.isEmpty {
                Text(title)
                    .fontWeight(.semibold)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if !detail.isEmpty {
                Text(detail)
                    .foregroundStyle(title.isEmpty ? .primary : .secondary)
                    .frame(maxWidth: 104)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(highlight ? ShaveTheme.forest.opacity(scheme == .dark ? 0.27 : 0.14)
                              : ShaveTheme.cardBackground(scheme), in: Capsule())
        .overlay {
            Capsule().strokeBorder(highlight ? ShaveTheme.forest.opacity(0.32) : ShaveTheme.cardBorder(scheme))
        }
        .accessibilityElement(children: .combine)
        .help([help ?? title, detail].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    private func preparationTile(_ detail: Preparation) -> some View {
        HStack(spacing: 7) {
            Image(systemName: detail.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 15)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(detail.title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(detail.value)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(detail.value == L10n.t("否", "No") ? .secondary : .primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .frame(height: 42)
        .background(ShaveTheme.subtleSurface(scheme), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(ShaveTheme.cardBorder(scheme))
        }
        .accessibilityElement(children: .combine)
        .help("\(detail.title) · \(detail.value)")
    }

    private func localizedFlag(_ value: String) -> String {
        switch value {
        case "是": return L10n.t("是", "Yes")
        case "否": return L10n.t("否", "No")
        default: return value
        }
    }
}
