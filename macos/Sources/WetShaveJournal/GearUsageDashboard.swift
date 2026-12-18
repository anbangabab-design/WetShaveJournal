import SwiftUI

private enum UsageMetric: String, Identifiable, CaseIterable {
    case monthly, frequency

    var id: Self { self }
    var title: String {
        self == .monthly ? L10n.t("月度器材", "Monthly gear") : L10n.t("使用频率", "Frequency")
    }
    var tint: Color { self == .monthly ? ShaveTheme.accent : ShaveTheme.forest }
    var symbol: String { self == .monthly ? "calendar" : "repeat" }

    func rows(in report: GearUsageReport) -> [GearUsageReport.Row] {
        self == .monthly ? report.monthly : report.frequency
    }

    func magnitude(_ row: GearUsageReport.Row) -> Double {
        self == .monthly ? Double(row.monthCount) : 1 / row.daysPerUse
    }

    func value(_ row: GearUsageReport.Row) -> String {
        switch self {
        case .monthly: L10n.t("\(row.monthCount) 次", "\(row.monthCount) uses")
        case .frequency: String(format: L10n.isEnglish ? "%.1f d/use" : "%.1f 天/次", row.daysPerUse)
        }
    }
}

struct GearUsageDashboard: View {
    let catalog: GearCatalogSnapshot
    let width: CGFloat
    @State private var month = JournalDateFormatter.monthKey.string(from: Date())
    @State private var category: GearCategory = .razor
    @State private var selected: UsageMetric = .monthly
    @State private var details: UsageMetric?

    var body: some View {
        let report = GearUsageReport(catalog: catalog, category: category, month: month, today: Date())
        SectionCard(inset: 14) {
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        controls(report)
                        Spacer(minLength: 0)
                        summary(report).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        controls(report)
                        summary(report)
                    }
                }
                Divider()
                if width >= 810 {
                    HStack(alignment: .top, spacing: 18) {
                        ranking(.monthly, report)
                        Divider()
                        ranking(.frequency, report)
                    }
                } else {
                    Picker("", selection: $selected) {
                        ForEach(UsageMetric.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    ranking(selected, report)
                }
            }
        }
        .sheet(item: $details) { metric in
            UsageRankingSheet(metric: metric, rows: metric.rows(in: report), category: category, month: month)
        }
    }

    @ViewBuilder private func controls(_ report: GearUsageReport) -> some View {
        HStack(spacing: 8) {
            Picker(L10n.t("器材", "Category"), selection: $category) {
                ForEach(GearCategory.allCases) { Text($0.displayName).tag($0) }
            }
            .labelsHidden().fixedSize()
            if width >= 810 || selected == .monthly {
                Picker(L10n.t("月份", "Month"), selection: $month) {
                    ForEach(report.months, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().fixedSize()
                .help(L10n.t("月份只影响月度器材", "Only applies to monthly gear"))
            }
        }
        .controlSize(.small)
    }

    private func summary(_ report: GearUsageReport) -> some View {
        let used = report.monthly.count
        let first = report.monthly.filter(\.firstMonth).count
        let up = report.monthly.filter { $0.change > 0 }.count
        return Group {
            if width < 810 && selected == .frequency {
                Text(L10n.t("累计用过 \(report.frequency.count) 款", "\(report.frequency.count) used overall"))
            } else {
                Text(
                    L10n.t(
                        "当月使用 \(used) 款  ·  首次 \(first) 款  ·  环比增加 \(up) 款",
                        "\(used) used this month  ·  \(first) new  ·  \(up) used more"))
            }
        }.font(.callout).foregroundStyle(.secondary).monospacedDigit()
    }

    private func ranking(_ metric: UsageMetric, _ report: GearUsageReport) -> some View {
        let rows = metric.rows(in: report)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if width >= 810 {
                    Image(systemName: metric.symbol).foregroundStyle(metric.tint)
                    Text(metric.title).font(.headline)
                }
                Text(metric == .monthly ? L10n.t("较上月", "vs prior month") : L10n.t("首次使用至今", "All time"))
                    .font(.caption).foregroundStyle(.secondary)
                    .help(
                        metric == .monthly
                            ? L10n.t("次数变化", "Change in uses")
                            : L10n.t(
                                "首次使用至今天数 ÷ 累计次数，包含借用和已出",
                                "Days since first use divided by uses, including borrowed and sold gear"))
                Spacer(minLength: 0)
                if rows.count > 3 {
                    Button {
                        details = metric
                    } label: {
                        HStack(spacing: 3) {
                            Text(L10n.t("全部 \(rows.count)", "All \(rows.count)"))
                            Image(systemName: "chevron.right").font(.caption2)
                        }
                    }.buttonStyle(.link).font(.callout)
                }
            }
            if let top = rows.first {
                ForEach(Array(rows.prefix(3).enumerated()), id: \.element.id) { index, row in
                    UsageRankRow(
                        metric: metric, row: row, rank: index + 1, peak: metric.magnitude(top),
                        showBar: width >= 395)
                }
            } else {
                Text(L10n.t("暂无使用记录", "No uses recorded")).foregroundStyle(.secondary).padding(.vertical, 6)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UsageRankRow: View {
    let metric: UsageMetric
    let row: GearUsageReport.Row
    let rank: Int
    let peak: Double
    var showBar = true

    var body: some View {
        HStack(spacing: 8) {
            Text(String(format: "%02d", rank))
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(metric.tint)
            Text(row.item.canonicalDisplayName)
                .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showBar {
                HStack(spacing: 8) {
                    Capsule().fill(metric.tint.opacity(0.11))
                        .overlay(alignment: .leading) {
                            GeometryReader { geo in
                                Capsule().fill(metric.tint)
                                    .frame(width: max(2, geo.size.width * metric.magnitude(row) / peak))
                            }
                        }
                        .frame(width: 72, height: 6)
                    annotation
                }
            } else {
                annotation
            }
            Text(metric.value(row)).fontWeight(.semibold)
                .frame(minWidth: metric == .monthly ? 39 : 75, alignment: .trailing)
        }
        .font(.system(size: 13)).monospacedDigit()
        .frame(minHeight: 22)
        .contentShape(Rectangle())
        .help("\(row.item.canonicalDisplayName) · \(row.item.status.displayName) · \(metric.value(row))")
        .accessibilityElement(children: .combine)
    }

    private var annotation: some View {
        Group {
            if metric == .frequency {
                Text(row.item.status.displayName).foregroundStyle(.secondary)
            } else if row.firstMonth {
                Text(L10n.t("首次", "New")).foregroundStyle(metric.tint)
            } else {
                Text(row.change == 0 ? "—" : String(format: "%+d", row.change))
                    .foregroundStyle(row.change > 0 ? ShaveTheme.forest : Color.secondary)
            }
        }
        .font(.caption)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: 28)
    }
}

private struct UsageRankingSheet: View {
    let metric: UsageMetric
    let rows: [GearUsageReport.Row]
    let category: GearCategory
    let month: String
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = rows.enumerated().filter {
            term.isEmpty || $0.element.item.canonicalDisplayName.localizedCaseInsensitiveContains(term)
        }
        VStack(spacing: 12) {
            HStack {
                Text(metric.title).font(.title3.bold())
                Text(category.displayName).foregroundStyle(.secondary)
                if metric == .monthly { Text(month).foregroundStyle(.secondary) }
                Spacer()
                Button(L10n.t("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField(L10n.t("搜索品牌或型号", "Search brand or model"), text: $query)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 6) {
                    if matches.isEmpty {
                        Text(L10n.t("没有匹配的器材", "No matching gear")).foregroundStyle(.secondary)
                    }
                    if let top = rows.first {
                        ForEach(matches, id: \.element.id) { index, row in
                            UsageRankRow(metric: metric, row: row, rank: index + 1, peak: metric.magnitude(top))
                        }
                    }
                }.padding(.trailing, 8)
            }
        }
        .padding(18)
        .frame(width: 570, height: min(480, 110 + CGFloat(rows.count) * 28))
    }
}
