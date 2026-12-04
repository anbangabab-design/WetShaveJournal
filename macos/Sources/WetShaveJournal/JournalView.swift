import SwiftUI
import AppKit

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
    @State private var lightboxPresentation: PhotoLightboxPresentation? = nil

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
    private func entryPhotoStripSection(photoSet: PhotoSet) -> some View {
        let orderedHashes = photoSet.orderedActiveHashes
        let coverHash = photoSet.effectiveCover
        if !orderedHashes.isEmpty {
            SectionCard {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(L10n.t("SOTD 照片", "Photos"))
                            .font(.system(size: 16.5, weight: .semibold))
                        TagPill(text: "\(orderedHashes.count)", neutral: true)
                            .fixedSize()
                        Spacer(minLength: 8)
                        Text(L10n.t("点击缩略图查看大图", "Click to view full size"))
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(Array(orderedHashes.enumerated()), id: \.element) { idx, hash in
                                let isCover = (hash == coverHash)
                                StoredPhotoThumbnailLoader(hash: hash, pixels: 260) { state in
                                    switch state {
                                    case .loading:
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(ShaveTheme.subtleSurface(scheme))
                                            ProgressView()
                                                .controlSize(.small)
                                        }
                                        .frame(width: 104, height: 104)

                                    case .ready(let cgImage):
                                        Button {
                                            let items = orderedHashes.map {
                                                LightboxPhotoItem(
                                                    id: $0,
                                                    source: .stored(hash: $0),
                                                    isCover: $0 == coverHash
                                                )
                                            }
                                            lightboxPresentation = PhotoLightboxPresentation(
                                                items: items,
                                                initialIndex: idx,
                                                title: "SOTD · \(entry.date)"
                                            )
                                        } label: {
                                            EntryDetailPhotoThumb(
                                                image: cgImage,
                                                isCover: isCover
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .help(L10n.t("点击打开灯箱查看大图", "Open in Lightbox"))

                                    case .pendingSync:
                                        PendingSyncPhotoTile(width: 128, height: 104)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    var body: some View {
        let proc = store.parsedProcess(for: entry)
        let photoSet = store.entryPhotoSet(for: entry.id)
        let setupTiles = buildPairedSetupTiles()
        let setupColumnCount = setupGridWidth >= 480 ? 2 : 1
        let setupColumns = Array(repeating: GridItem(.flexible(), spacing: 12), count: setupColumnCount)
        let tileEstimatedWidth = setupColumnCount == 2 ? (setupGridWidth - 12) * 0.5 : setupGridWidth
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

                // 顶部标题栏 + 紧凑复制 / 编辑 / 删除（窄屏自动换行，按钮绝不截断成 复...）
                VStack(alignment: .leading, spacing: 10) {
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

                    if proc.result != nil || proc.irritation != nil {
                        FlowLayout(spacing: 6, lineSpacing: 6) {
                            if let res = proc.result {
                                TagPill(text: res.fullDescription, color: ShaveTheme.forest, filled: true)
                            }
                            if let irr = proc.irritation {
                                TagPill(text: irr.displayName, color: ShaveTheme.irritationColor(irr))
                            }
                        }
                    }
                }

                // 紧凑横向 SOTD 照片缩略图条（主图首位，仅存在活跃照片时展示）
                entryPhotoStripSection(photoSet: photoSet)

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
                            LazyVGrid(columns: setupColumns, spacing: 12) {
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

                ShaveProcessSection(entry: entry, process: proc)
            }
            .padding(22)
        }
        .sheet(item: $lightboxPresentation) { presentation in
            PhotoLightboxView(presentation: presentation)
                .environmentObject(store)
        }
    }
}

private struct EntryDetailPhotoThumb: View {
    @Environment(\.colorScheme) private var scheme
    let image: CGImage
    let isCover: Bool
    @State private var isHovered: Bool = false

    var body: some View {
        Color.clear
            .frame(width: 104, height: 104)
            .overlay {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if isCover {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8.5))
                        Text(L10n.t("主图", "Cover"))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isHovered ? ShaveTheme.accent : ShaveTheme.cardBorder(scheme), lineWidth: isHovered ? 1.6 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onHover { isHovered = $0 }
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

    private var preparation: [(title: String, value: String)] {
        let towel = entry.fieldValue(for: "是否热敷")
        return [
            (L10n.t("取皂", "Loading"), L10n.loadingDisplay(entry.loadingMethod)),
            (L10n.t("起泡", "Lather"), L10n.latheringDisplay(entry.pureLatheringMethod)),
            (L10n.t("热敷", "Hot Towel"), localizedFlag(towel.isEmpty && entry.hotTowel ? "是" : towel)),
            (L10n.t("浴后", "Post-Shower"), localizedFlag(entry.afterShower)),
            (L10n.t("明矾", "Alum"), localizedFlag(entry.alum))
        ].filter { !$0.value.isEmpty }
    }

    var body: some View {
        let details = preparation
        let hasSteps = !process.passes.isEmpty
        let hasNote = !process.note.isEmpty

        SectionCard {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.t("流程与过程", "Shave Details"))
                    .font(.system(size: 17.5, weight: .semibold))

                if hasSteps {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionLabel(L10n.t("剃须步骤", "Passes"))
                        FlowLayout(spacing: 8, lineSpacing: 8) {
                            ForEach(Array(process.passes.enumerated()), id: \.offset) { _, step in
                                HStack(spacing: 6) {
                                    Text(step.pass.displayName)
                                        .fontWeight(.semibold)
                                    if !step.setting.isEmpty {
                                        Text(L10n.t("\(step.setting) 档", "Setting \(step.setting)"))
                                            .foregroundStyle(ShaveTheme.accent)
                                    }
                                }
                                .font(.system(size: 14.5))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6.5)
                                .background(ShaveTheme.subtleSurface(scheme), in: Capsule())
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }

                if hasNote {
                    VStack(alignment: .leading, spacing: 6) {
                        sectionLabel(L10n.t("过程备注", "Notes"))
                        Text(process.note)
                            .font(.system(size: 15.5))
                            .lineSpacing(4.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(ShaveTheme.accent.opacity(0.45))
                            .frame(width: 2.5)
                            .accessibilityHidden(true)
                    }
                }

                if !details.isEmpty {
                    if hasSteps || hasNote { Divider() }
                    FlowLayout(spacing: 20, lineSpacing: 10) {
                        ForEach(details, id: \.title) { detail in
                            let title = Text(detail.title).foregroundColor(.secondary)
                            let value = Text(detail.value).fontWeight(.medium)
                            Text("\(title)  \(value)")
                                .font(.system(size: 14))
                                .lineLimit(1)
                                .frame(maxWidth: 210, alignment: .leading)
                                .help(detail.value)
                        }
                    }
                }

                if !hasSteps && !hasNote && details.isEmpty {
                    Text(L10n.t("本篇未记录详细流程", "No shave details recorded"))
                        .font(.system(size: 14.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func localizedFlag(_ value: String) -> String {
        switch value {
        case "是": return L10n.t("是", "Yes")
        case "否": return L10n.t("否", "No")
        default: return value
        }
    }
}
