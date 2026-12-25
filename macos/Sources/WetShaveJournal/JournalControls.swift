import SwiftUI

extension JournalFilters {
    enum Criterion: CaseIterable {
        case result, comfort, interval
    }

    var applied: [Criterion] {
        Criterion.allCases.filter { label(for: $0) != nil }
    }

    func label(for criterion: Criterion) -> String? {
        switch criterion {
        case .result: return result?.displayName
        case .comfort: return irritation?.displayName
        case .interval: return interval?.label(isEnglish: L10n.isEnglish)
        }
    }

    mutating func remove(_ criterion: Criterion) {
        switch criterion {
        case .result: result = nil
        case .comfort: irritation = nil
        case .interval: interval = nil
        }
    }

    mutating func clearCriteria() {
        for criterion in Criterion.allCases { remove(criterion) }
    }
}

struct JournalSearchBar<CalendarButton: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var filters: JournalFilters
    let count: Int
    @ViewBuilder var calendarButton: () -> CalendarButton
    @State private var showingFilters = false

    private var countLabel: String { L10n.t("\(count) 篇", "\(count) entries") }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L10n.t("搜索日期、器材或过程", "Search date, gear, notes"), text: $filters.searchText)
                        .textFieldStyle(.plain)
                        .frame(minWidth: 35)
                    if !filters.searchText.isEmpty {
                        Button { filters.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("清除搜索", "Clear search"))
                    }
                }
                .font(.system(size: 14))
                .padding(.horizontal, 12)
                .frame(height: 37)
                .background(ShaveTheme.cardBackground(scheme), in: Capsule())
                .overlay(Capsule().stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1))

                Button { showingFilters.toggle() } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .foregroundStyle(filters.applied.isEmpty && !showingFilters ? Color.primary : ShaveTheme.accent)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 37, height: 37)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: Circle())
                .help(L10n.t("筛选日记", "Filter entries"))
                .accessibilityLabel(L10n.t("筛选日记", "Filter entries"))
                .popover(isPresented: $showingFilters, arrowEdge: .bottom) { filterOptions }
                calendarButton()
            }
            if filters.isActive {
                FlowLayout(spacing: 6) {
                    ForEach(filters.applied, id: \.self) { item in
                        if let title = filters.label(for: item) {
                            Button { filters.remove(item) } label: {
                                HStack(spacing: 5) {
                                    Text(title)
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                                }
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(ShaveTheme.accentSoft, in: Capsule())
                            }
                            .foregroundStyle(ShaveTheme.readableInk(ShaveTheme.accent, scheme: scheme))
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.t("移除筛选 \(title)", "Remove filter \(title)"))
                        }
                    }
                    Text(countLabel).foregroundStyle(.secondary).padding(.vertical, 4)
                    Button(L10n.t("清除", "Clear")) { filters = JournalFilters() }
                        .buttonStyle(.plain).foregroundStyle(ShaveTheme.accent).padding(.vertical, 4)
                }
                .font(.system(size: 12.5, weight: .medium))
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
    }

    private var filterOptions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("筛选日记", "Filter entries")).font(.headline)
            Grid(alignment: .leading, verticalSpacing: 12) {
                GridRow {
                    Text(L10n.t("效果", "Result"))
                    Picker("", selection: $filters.result) {
                        Text(L10n.t("全部效果", "All results")).tag(ShaveResult?.none)
                        ForEach(ShaveResult.allCases) { Text($0.displayName).tag(Optional($0)) }
                    }.accessibilityLabel(L10n.t("效果", "Result"))
                }
                GridRow {
                    Text(L10n.t("肤感", "Comfort"))
                    Picker("", selection: $filters.irritation) {
                        Text(L10n.t("全部肤感", "All comfort levels")).tag(IrritationLevel?.none)
                        ForEach(IrritationLevel.allCases) { Text($0.displayName).tag(Optional($0)) }
                    }.accessibilityLabel(L10n.t("肤感", "Comfort"))
                }
                GridRow {
                    Text(L10n.t("间隔", "Interval"))
                    Picker("", selection: $filters.interval) {
                        Text(L10n.t("全部间隔", "All intervals")).tag(ShaveIntervalBucket?.none)
                        ForEach(ShaveIntervalBucket.allCases, id: \.self) {
                            Text($0.label(isEnglish: L10n.isEnglish)).tag(Optional($0))
                        }
                    }.accessibilityLabel(L10n.t("间隔", "Interval"))
                }
            }
            .labelsHidden()
            Divider()
            HStack {
                Button(L10n.t("重置", "Reset")) { filters.clearCriteria() }
                    .disabled(filters.applied.isEmpty)
                Spacer()
                Text(countLabel).foregroundStyle(.secondary)
                Button(L10n.t("完成", "Done")) { showingFilters = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 255)
        .padding(18)
    }
}

struct JournalNavigation {
    let previous: String?
    let next: String?

    init(entries: [JournalEntry], current: String) {
        let index = entries.firstIndex { $0.id == current }
        previous = index.flatMap { $0 > 0 ? entries[$0 - 1].id : nil }
        next = index.flatMap { $0 + 1 < entries.count ? entries[$0 + 1].id : nil }
    }
}
