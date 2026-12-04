import SwiftUI

/// 紧凑 1:1 正方形器材卡片（v1.4.2）：
/// - 严格锁定 1:1 宽高比（边长约 165–185pt），内容永不撑破正方形比例
/// - 顶部：左原形品牌 Logo（38pt 高，宽标自适应）+ 右使用次数角标与状态小圆点
/// - 中部：品牌小字（混搭刷展示「毛结 × 手柄」）+ 醒目型号主标题（最多 2 行截断，悬浮显示完整信息）
/// - 底部：精简核心属性胶囊单行自动收敛（自动隐藏放不下的尾标，绝不溢出）
struct GearCardView: View {
    @EnvironmentObject private var store: JournalStore
    @Environment(\.colorScheme) private var scheme
    @State private var showsUsageHistory = false
    @State private var loadedCoverHash: String = ""
    @State private var loadedCoverState: CoverLoadState = .idle

    let item: GearItem
    let onEdit: () -> Void
    let onOpenJournalEntry: (String) -> Void

    private static let cardThumbnailPixels = 384

    private enum CoverLoadState {
        case idle
        case ready(CGImage)
        case pendingSync
    }

    private struct CompactPill: Identifiable {
        let id: String
        let text: String
        let tint: Color?
    }

    private var coverHash: String? {
        store.gearCoverPhotoHash(for: item)
    }

    private var readyCoverImage: CGImage? {
        guard let hash = coverHash else { return nil }
        if let hit = store.photoStorage.cachedThumbnail(hash: hash, pixels: Self.cardThumbnailPixels) {
            return hit
        }
        if loadedCoverHash == hash, case .ready(let img) = loadedCoverState {
            return img
        }
        return nil
    }

    private var isCoverPendingSync: Bool {
        guard let hash = coverHash else { return false }
        if store.photoStorage.cachedThumbnail(hash: hash, pixels: Self.cardThumbnailPixels) != nil {
            return false
        }
        if loadedCoverHash == hash, case .pendingSync = loadedCoverState {
            return true
        }
        return false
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

    private var brandSubtitle: String {
        let brandText = L10n.brandDisplay(item.brand)
        if let hb = hybridHandle {
            return "\(brandText) × \(L10n.handleTag(hb))"
        }
        return brandText
    }

    private var bottomPills: [CompactPill] {
        var result: [CompactPill] = []
        if isCoverPendingSync {
            result.append(CompactPill(id: "photo-pending", text: L10n.t("照片待同步", "Photo Pending"), tint: ShaveTheme.amber))
        }
        if item.status == .wishlist {
            result.append(CompactPill(id: "wishlist", text: item.status.displayName, tint: ShaveTheme.slate))
        }
        if let ks = brushKnotSize {
            result.append(CompactPill(id: "knot-\(ks)", text: ks, tint: ShaveTheme.accent))
        }
        if item.category.supportsSample && item.isSample {
            result.append(CompactPill(id: "sample", text: L10n.t("小样", "Sample"), tint: ShaveTheme.slate))
        }
        let specs = GearSpecFormatter.specTags(for: item)
        for (idx, tag) in specs.prefix(4).enumerated() {
            result.append(CompactPill(id: "spec-\(idx)-\(tag)", text: tag, tint: nil))
        }
        return result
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
        specParts.append(contentsOf: GearSpecFormatter.specTags(for: item))
        if !specParts.isEmpty {
            lines.append(specParts.joined(separator: " · "))
        }

        var metaParts: [String] = [item.status.displayName]
        if item.isPending {
            metaParts.append(L10n.t("待确认", "Pending"))
        }
        if isCoverPendingSync {
            metaParts.append(L10n.t("实拍照片待同步", "Photo pending sync"))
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

    private var photoUseCountBadge: some View {
        Text(L10n.t("\(item.count) 次", "\(item.count)"))
            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
            .foregroundStyle(Color.white.opacity(item.count > 0 ? 0.96 : 0.78))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.42))
                    .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 0.6))
            )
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
        let heroImage = readyCoverImage
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Button(action: onEdit) {
                    if let heroImage {
                        photoCardContents(image: heroImage)
                    } else {
                        cardContents
                    }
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
            .overlay(alignment: heroImage != nil ? .bottomTrailing : .topTrailing) {
                Group {
                    if item.count > 0 {
                        Button {
                            showsUsageHistory.toggle()
                        } label: {
                            if heroImage != nil {
                                photoUseCountBadge
                            } else {
                                useCountBadge
                            }
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("查看使用历史", "View Usage History"))
                        .accessibilityLabel(L10n.t("使用历史，\(item.count) 次", "Usage history, \(item.count) uses"))
                        .popover(isPresented: $showsUsageHistory, arrowEdge: .top) {
                            usageHistoryPopover
                        }
                    } else {
                        Group {
                            if heroImage != nil {
                                photoUseCountBadge
                            } else {
                                useCountBadge
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .padding(heroImage != nil ? EdgeInsets(top: 0, leading: 0, bottom: 9, trailing: 10) : EdgeInsets(top: 12, leading: 0, bottom: 0, trailing: 12))
            }
            .task(id: "\(coverHash ?? "")|\(store.photoReloadToken)") {
                await loadCoverThumbnailIfNeeded()
            }
    }

    private func loadCoverThumbnailIfNeeded() async {
        guard let hash = coverHash else {
            loadedCoverHash = ""
            loadedCoverState = .idle
            return
        }
        if let hit = store.photoStorage.cachedThumbnail(hash: hash, pixels: Self.cardThumbnailPixels) {
            loadedCoverHash = hash
            loadedCoverState = .ready(hit)
            return
        }
        loadedCoverHash = hash
        loadedCoverState = .idle
        do {
            let img = try await store.photoStorage.thumbnail(hash: hash, pixels: Self.cardThumbnailPixels)
            guard !Task.isCancelled else { return }
            loadedCoverHash = hash
            loadedCoverState = .ready(img)
        } catch {
            guard !Task.isCancelled else { return }
            loadedCoverHash = hash
            loadedCoverState = .pendingSync
        }
    }

    private func photoCardContents(image: CGImage) -> some View {
        let isMutedStatus = (item.status == .sold || item.status == .outOfStock)
        return ZStack {
            // 严格锁定 1:1 铺满裁剪，绝不撑破网格比例
            Color.clear
                .overlay {
                    Image(decorative: image, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                }
                .clipped()
                .saturation(isMutedStatus ? 0.55 : 1.0)

            if isMutedStatus {
                Color.black.opacity(0.22)
            }

            // 底部轻渐变 + 轻毛玻璃衬底，确保型号与使用次数在任意底图上清晰可读
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .frame(height: 62)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black.opacity(0.82), location: 0.42),
                                .init(color: .black, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.16), location: 0.0),
                    .init(color: Color.clear, location: 0.28),
                    .init(color: Color.black.opacity(0.12), location: 0.52),
                    .init(color: Color.black.opacity(0.76), location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 0) {
                // 顶部：左上克制品牌角标 + 右上轻状态提示
                HStack(alignment: .top, spacing: 6) {
                    BrandAvatarView(
                        brand: item.brand,
                        size: 18,
                        maxWidth: 38,
                        category: item.category,
                        alignment: .center
                    )
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.regularMaterial)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.white.opacity(0.22), lineWidth: 0.6)
                    )
                    .shadow(color: .black.opacity(0.18), radius: 3, y: 1)

                    Spacer(minLength: 4)

                    if item.isPending || !item.status.isDefaultNormal {
                        HStack(spacing: 4) {
                            if item.isPending {
                                Circle()
                                    .fill(ShaveTheme.amber)
                                    .frame(width: 6.5, height: 6.5)
                            }
                            if !item.status.isDefaultNormal {
                                Circle()
                                    .fill(ShaveTheme.statusColor(for: item.status))
                                    .frame(width: 6.5, height: 6.5)
                                Text(item.status.displayName)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.48)))
                    }
                }
                .padding(.top, 9)
                .padding(.horizontal, 9)

                Spacer(minLength: 0)

                // 底部：型号主标题 + 为右下角可点击使用次数角标预留空间
                HStack(alignment: .bottom, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        if let hb = hybridHandle {
                            Text(L10n.handleTag(hb))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.82))
                                .lineLimit(1)
                        }
                        Text(item.model)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    photoUseCountBadge
                        .hidden()
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 9)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }

    private var cardContents: some View {
        let pills = bottomPills
        let contentOpacity = ShaveTheme.gearCardContentOpacity(status: item.status)
        return VStack(alignment: .leading, spacing: 0) {
            // 顶部：左原形 Logo（38pt 高）+ 右使用次数角标与状态小圆点
            HStack(alignment: .top, spacing: 6) {
                BrandAvatarView(
                    brand: item.brand,
                    size: 38,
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

                    useCountBadge
                        .hidden()
                        .accessibilityHidden(true)
                }
            }

            Spacer(minLength: 8)

            // 中部：品牌小字 + 醒目型号主标题（最多 2 行截断）
            VStack(alignment: .leading, spacing: 3) {
                Text(brandSubtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(item.model)
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            // 底部：精简核心属性胶囊（单行自动收敛不溢出）；无属性时展示克制的最近使用日期
            if !pills.isEmpty {
                SingleLineFittingTagRow(spacing: 4) {
                    ForEach(pills) { pill in
                        CompactSpecCapsule(text: pill.text, tint: pill.tint)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(
                    item.lastUsedDate.isEmpty
                        ? L10n.t("尚未使用", "Unused")
                        : L10n.t("最近 \(item.lastUsedDate)", "Last \(item.lastUsedDate)")
                )
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            }
        }
        .opacity(contentOpacity)
        .padding(12)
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
