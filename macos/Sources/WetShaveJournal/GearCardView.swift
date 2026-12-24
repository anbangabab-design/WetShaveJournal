import SwiftUI

struct GearCardView: View {
    @EnvironmentObject private var store: JournalStore
    @Environment(\.colorScheme) private var scheme
    @State private var showsUsageHistory = false

    let item: GearItem
    let onEdit: () -> Void
    let onOpenJournalEntry: (String) -> Void

    private(set) var sizing = GearCardSizing()
    private var compact: Bool { sizing.width < 164 }

    private struct CompactPill: Identifiable {
        let id: String
        let text: String
        let tint: Color?
    }

    private var hybridHandle: String? {
        guard item.category == .brush,
              let hb = item.handleBrand?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hb.isEmpty,
              hb.lowercased() != item.brand.lowercased() else { return nil }
        return hb
    }

    private var brushKnotSize: String? {
        guard item.category == .brush,
              let ks = item.knotSize?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ks.isEmpty else { return nil }
        return ks
    }

    private var brandSubtitle: String? {
        let brandText = GearCardText.brandLabel(brand: item.brand, model: item.model)
        if let hb = hybridHandle {
            return [brandText, L10n.handleTag(hb)].compactMap { $0 }.joined(separator: " × ")
        }
        return brandText
    }

    private var bottomPills: [CompactPill] {
        var result: [CompactPill] = []
        if item.status == .wishlist {
            result.append(CompactPill(id: "wishlist", text: item.status.displayName, tint: ShaveTheme.slate))
        }
        if let ks = brushKnotSize {
            result.append(CompactPill(id: "knot-\(ks)", text: ks, tint: ShaveTheme.accent))
        }
        if item.category.supportsSample && item.isSample {
            result.append(CompactPill(id: "sample", text: L10n.t("小样", "Sample"), tint: ShaveTheme.slate))
        }
        if item.category.supportsSample {
            if let family = item.productValues(.scentFamilies).first {
                result.append(CompactPill(id: "family", text: GearProductField.scentFamilies.display(family), tint: nil))
            } else if item.productAttributes?["scentFamilies"] == nil,
                      let notes = item.scentNotes, let guess = ScentEstimate.family(notes: notes) {
                let label = GearProductField.scentFamilies.display(guess)
                result.append(CompactPill(id: "estimate", text: label + L10n.t("·推测", " (est.)"), tint: ShaveTheme.amber))
            }
            if let style = item.productValues(.shavingStyle).first {
                result.append(CompactPill(id: "shavingStyle", text: GearProductField.shavingStyle.display(style), tint: nil))
            }
            if item.category == .afterShave, item.linkedSoapKey != nil {
                result.append(CompactPill(id: "matching-soap", text: L10n.t("同款套装", "Matching Set"), tint: nil))
            }
            if let base = item.soapBase {
                result.append(CompactPill(id: "base", text: SoapBaseDisplay.shortName(base), tint: nil))
            }
            if item.category == .soap, let value = item.productValues(.soapFormula).first {
                result.append(CompactPill(id: "soapFormula", text: GearProductField.soapFormula.display(value), tint: nil))
            }
            return result
        }
        let specs = store.catalogSnapshot.librarySpecTags(for: item)
        for (idx, tag) in specs.prefix(4).enumerated() {
            result.append(CompactPill(id: "spec-\(idx)-\(tag)", text: tag, tint: nil))
        }
        return result
    }

    // Keep form and alcohol together even when the matching set and scent tags fill the row.
    private var afterShaveSummary: String? {
        guard item.category == .afterShave else { return nil }
        let fields: [GearProductField] = [.afterShaveType, .alcohol]
        let parts = fields.compactMap { field -> String? in
            guard let value = item.productValues(field).first else { return nil }
            if field == .alcohol, value == "含酒精" { return L10n.t(value, "Alcohol") }
            return field.display(value)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var fullHoverSummary: String {
        var lines: [String] = []
        let brandText = L10n.brandDisplay(item.brand)
        let isGenericBrand = item.brand.isEmpty || item.brand == "品牌未注明" || item.brand == "无品牌" || item.brand == "仿刀"
        let titleLine: String
        if isGenericBrand || item.model.lowercased().hasPrefix(brandText.lowercased()) {
            titleLine = item.model
        } else {
            titleLine = "\(brandText) \(item.model)"
        }
        if let hb = hybridHandle {
            lines.append("\(titleLine)（\(L10n.handleTag(hb))）")
        } else {
            lines.append(titleLine)
        }

        var specParts: [String] = []
        if let ks = brushKnotSize { specParts.append(ks) }
        if item.category.supportsSample && item.isSample { specParts.append(L10n.t("小样", "Sample")) }
        if item.category == .soap {
            // The full ingredients are listed below. Omit the abbreviated ingredient tag here.
            for field in [GearProductField.soapFormula, .scentFamilies, .shavingStyle] {
                specParts += item.productValues(field).map(field.display)
            }
            if let base = item.soapBase { specParts.append(base) }
        } else {
            specParts.append(contentsOf: GearSpecFormatter.specTags(for: item, onCard: true))
        }
        if !specParts.isEmpty {
            lines.append(specParts.joined(separator: " · "))
        }
        if item.category == .afterShave, item.linkedSoapKey != nil {
            lines.append(L10n.t("同款套装", "Matching Set"))
        }

        if let notes = item.scentNotes, !notes.isEmpty {
            lines.append("\(L10n.t("具体香调", "Detailed Scent Notes")) · \(notes)")
        }
        let ingredients = item.productValues(.ingredients)
        if !ingredients.isEmpty {
            lines.append("\(GearProductField.ingredients.label) · \(ingredients.joined(separator: "、"))")
        }

        var metaParts: [String] = [item.status.displayName]
        if item.isPending {
            metaParts.append(L10n.t("待确认", "Pending"))
        }
        metaParts.append(L10n.t("使用 \(item.count) 次", "\(item.count) uses"))
        if !item.lastUsedDate.isEmpty {
            metaParts.append(L10n.t("最近 \(item.lastUsedDate)", "Last \(item.lastUsedDate)"))
        }
        lines.append(metaParts.joined(separator: " · "))
        return lines.joined(separator: "\n")
    }

    private var useCountBadge: some View {
        Text(L10n.t("\(item.count) 次", "\(item.count)"))
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(item.count > 0 ? ShaveTheme.accent : .secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(item.count > 0 ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme)))
    }

    private var usageHistoryPopover: some View {
        GearUsageHistoryPopover(
            title: L10n.t("使用历史", "Usage History"),
            subtitle: item.canonicalDisplayName,
            history: store.catalogSnapshot.usageHistory(for: item),
            onSelect: { entryID in
                showsUsageHistory = false
                onOpenJournalEntry(entryID)
            }
        ) { use in
            HStack(spacing: 8) {
                Text(L10n.gearUseDate(use.date))
                Spacer(minLength: 4)
                Text(L10n.gearUseOrdinal(use.ordinal))
                    .foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Button(action: onEdit) {
                    cardContents
                }
                .buttonStyle(.plain)
                .help(fullHoverSummary)
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ShaveTheme.gearCardBackground(status: item.status, scheme: scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(
                        ShaveTheme.gearCardBorder(status: item.status, isPending: item.isPending, scheme: scheme),
                        lineWidth: (item.isPending || item.status == .borrowed) ? 1.25 : 1
                    )
                    .allowsHitTesting(false)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Group {
                    if !compact && item.count > 0 {
                        Button {
                            showsUsageHistory.toggle()
                        } label: {
                            useCountBadge
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("查看使用历史", "View Usage History"))
                        .accessibilityLabel(L10n.t("使用历史，\(item.count) 次", "Usage history, \(item.count) uses"))
                        .popover(isPresented: $showsUsageHistory, arrowEdge: .top) {
                            usageHistoryPopover
                        }
                    } else if !compact {
                        useCountBadge.allowsHitTesting(false)
                    }
                }
                .padding([.top, .trailing], 12)
            }
    }

    private var cardContents: some View {
        let pills = bottomPills
        let afterShave = afterShaveSummary
        let smallLogo = compact || (afterShave != nil && sizing.width < 176)
        let contentOpacity = ShaveTheme.gearCardContentOpacity(status: item.status)
        return VStack(alignment: .leading, spacing: 0) {
            // 顶部：左原形 Logo（38pt 高）+ 右使用次数角标与状态小圆点
            HStack(alignment: .top, spacing: 6) {
                BrandAvatarView(
                    brand: item.brand,
                    size: smallLogo ? 30 : 38,
                    maxWidth: 68,
                    category: item.category,
                    alignment: .leading
                )

                Spacer(minLength: 4)

                HStack(alignment: .center, spacing: 5) {
                    if item.isPending {
                        Circle()
                            .fill(ShaveTheme.amber)
                            .frame(width: 7, height: 7)
                            .help(L10n.t("待确认", "Pending"))
                    }

                    Circle()
                        .fill(ShaveTheme.statusColor(for: item.status))
                        .frame(width: 7, height: 7)
                        .help(item.status.displayName)

                    if !compact { useCountBadge.hidden().accessibilityHidden(true) }
                }
            }

            Spacer(minLength: 4)

            // 中部：品牌小字 + 醒目型号主标题（最多 2 行截断）
            VStack(alignment: .leading, spacing: 3) {
                if !compact, let brandSubtitle {
                    Text(brandSubtitle)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .help(brandSubtitle)
                }
                Text(compact ? store.catalogSnapshot.modelLabel(for: item) : item.model)
                    .font(.system(size: compact ? 13 : 15.5, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: afterShave == nil)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let afterShave {
                    Text(afterShave)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
            }

            Spacer(minLength: 4)

            if !compact {
                if !pills.isEmpty {
                    SingleLineFittingTagRow(spacing: 4) {
                        ForEach(pills) { pill in
                            CompactSpecCapsule(text: pill.text, tint: pill.tint)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(item.lastUsedDate.isEmpty
                     ? L10n.t("尚未使用", "Unused")
                     : L10n.t("最近 \(item.lastUsedDate)", "Last \(item.lastUsedDate)"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 3)
            }
        }
        .opacity(contentOpacity)
        .padding(smallLogo ? 9 : 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
    }
}

struct GearUsageHistoryPopover<Usage: Identifiable, RowLabel: View>: View where Usage.ID == String {
    let title: String
    let subtitle: String
    let history: [Usage]
    var preferredWidth: CGFloat = 274
    var rowHeight: CGFloat = 34
    let onSelect: (String) -> Void
    @ViewBuilder let rowLabel: (Usage) -> RowLabel

    @State private var measuredContentHeight: CGFloat = 0

    var body: some View {
        let estimatedHeight = CGFloat(history.count) * rowHeight
        let resolvedHeight = min(272, max(estimatedHeight, measuredContentHeight))

        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(history) { use in
                        Button {
                            onSelect(use.id)
                        } label: {
                            HStack(spacing: 8) {
                                rowLabel(use)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(ShaveTheme.accent)
                                    .accessibilityHidden(true)
                            }
                            .font(.system(size: 14))
                            .frame(minHeight: rowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { measuredContentHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, newHeight in
                                measuredContentHeight = newHeight
                            }
                    }
                )
            }
            .frame(height: resolvedHeight)
        }
        .padding(14)
        .frame(width: preferredWidth)
    }
}

private struct CompactSpecCapsule: View {
    @Environment(\.colorScheme) private var scheme
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 11.5, weight: tint != nil ? .semibold : .medium, design: tint == ShaveTheme.accent ? .monospaced : .default))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(
                        tint != nil
                            ? tint!.opacity(0.13)
                            : ShaveTheme.neutralPillBackground(scheme)
                    )
            )
            .foregroundStyle(
                tint ?? Color.primary.opacity(0.76)
            )
    }
}

/// 单行自适应收敛胶囊布局：只摆放当前宽度内容得下的胶囊，放不下的自动隐藏，绝不换行撑破 1:1 正方形或半截裁切
private struct SingleLineFittingTagRow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var usedWidth: CGFloat = 0
        var maxHeight: CGFloat = 0
        var placedCount = 0

        for subview in subviews {
            let natural = subview.sizeThatFits(.unspecified)
            let needed = placedCount == 0 ? min(natural.width, maxWidth) : (usedWidth + spacing + natural.width)
            if placedCount > 0 && needed > maxWidth {
                break
            }
            usedWidth = needed
            maxHeight = max(maxHeight, natural.height)
            placedCount += 1
        }
        return CGSize(width: min(maxWidth, usedWidth), height: maxHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var placedCount = 0

        for subview in subviews {
            let natural = subview.sizeThatFits(.unspecified)
            if placedCount == 0 {
                let width = min(natural.width, bounds.width)
                let y = bounds.midY - natural.height / 2
                subview.place(
                    at: CGPoint(x: currentX, y: y),
                    proposal: ProposedViewSize(width: width, height: natural.height)
                )
                currentX += width + spacing
                placedCount += 1
            } else if currentX + natural.width <= bounds.maxX + 0.5 {
                let y = bounds.midY - natural.height / 2
                subview.place(
                    at: CGPoint(x: currentX, y: y),
                    proposal: ProposedViewSize(width: natural.width, height: natural.height)
                )
                currentX += natural.width + spacing
                placedCount += 1
            } else {
                // 超出单行空间的尾标移出可见区域并置零尺寸，防止溢出或半截截断
                subview.place(
                    at: CGPoint(x: bounds.maxX + 1000, y: bounds.minY),
                    proposal: ProposedViewSize(width: 0, height: 0)
                )
            }
        }
    }
}
