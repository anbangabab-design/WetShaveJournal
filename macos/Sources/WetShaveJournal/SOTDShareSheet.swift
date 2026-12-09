import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 杂志风 SOTD 分享图预览与导出弹窗

enum SOTDSharePhotoRequest: Hashable {
    case textOnly
    case photo(hash: String, reload: UInt64)
    case unavailable

    static func resolve(options: SOTDShareCardOptions, hashes: [String], reload: UInt64) -> Self {
        if options.forceTextOnly { return .textOnly }
        if let selected = options.selectedPhotoHash {
            // A detached selection must never silently fall back to a different photo.
            return hashes.contains(selected) ? .photo(hash: selected, reload: reload) : .unavailable
        }
        guard let first = hashes.first else { return .textOnly }
        return .photo(hash: first, reload: reload)
    }

    func canRender(loaded request: Self?, hasImage: Bool) -> Bool {
        switch self {
        case .textOnly: return true
        case .photo: return request == self && hasImage
        case .unavailable: return false
        }
    }
}

struct SOTDShareRenderKey: Equatable {
    let request: SOTDSharePhotoRequest
    let options: SOTDShareCardOptions
    let payload: SOTDShareCardPayload
    let logoRevision: Int
}

private struct SOTDSharePhotoLoad {
    let request: SOTDSharePhotoRequest
    let image: CGImage? // nil after a completed, failed load
}

private struct SOTDShareRenderSnapshot {
    let key: SOTDShareRenderKey
    let card: SOTDShareRenderedCard
}

struct SOTDShareSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var brandLogos = BrandLogoCache.shared

    let entry: JournalEntry

    @State private var options = SOTDShareCardOptions()
    @State private var photoLoad: SOTDSharePhotoLoad?
    @State private var renderedSnapshot: SOTDShareRenderSnapshot?
    @State private var failedRenderKey: SOTDShareRenderKey?
    @State private var statusBanner: String? = nil

    private var photoSet: PhotoSet {
        store.entryPhotoSet(for: entry.id)
    }

    private var orderedHashes: [String] {
        photoSet.orderedActiveHashes
    }

    private var coverHash: String? {
        photoSet.effectiveCover
    }

    private var photoRequest: SOTDSharePhotoRequest {
        .resolve(options: options, hashes: orderedHashes, reload: store.photoReloadToken)
    }

    private var activePhotoHash: String? {
        guard case .photo(let hash, _) = photoRequest else { return nil }
        return hash
    }

    private var photoLoadFailed: Bool {
        if photoRequest == .unavailable { return true }
        guard case .photo = photoRequest, let photoLoad, photoLoad.request == photoRequest else { return false }
        return photoLoad.image == nil
    }

    private var renderKey: SOTDShareRenderKey {
        SOTDShareRenderKey(request: photoRequest, options: options, payload: payload, logoRevision: brandLogos.cacheRevision)
    }

    private var renderedCard: SOTDShareRenderedCard? {
        guard let renderedSnapshot, renderedSnapshot.key == renderKey else { return nil }
        return renderedSnapshot.card
    }

    private var payload: SOTDShareCardPayload {
        SOTDShareCardPayload.make(from: entry, store: store, language: options.language)
    }

    var body: some View {
        let _ = store.language
        let currentPayload = payload
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let idealW = min(1040, max(820, screenFrame.width - 160))
        let idealH = min(820, max(620, screenFrame.height - 120))

        VStack(spacing: 0) {
            // 顶部标题栏
            HStack(spacing: 12) {
                Image(systemName: "photo.artframe")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(ShaveTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("生成 SOTD 分享图", "Create SOTD Share Card"))
                        .font(.system(size: 18, weight: .bold))
                    Text("SOTD · \(entry.date)")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let card = renderedCard {
                    Text("\(card.pixelWidth) × \(card.pixelHeight) px · 2× PNG")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(ShaveTheme.subtleSurface(scheme)))
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)

            Divider()

            HStack(spacing: 0) {
                // 左侧：2× ImageRenderer 实时所见即所得预览
                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ShaveTheme.canvasBackground(scheme))

                Divider()

                // 右侧：3 组克制控制开关 + 多图切换 + 降级/待同步提示
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        // 1. 配色
                        controlBlock(title: L10n.t("配色风格", "Color Style")) {
                            Picker("Theme", selection: $options.theme) {
                                ForEach(SOTDShareTheme.allCases) { t in
                                    Text(t.displayName).tag(t)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        controlBlock(title: L10n.t("卡片语言", "Card Language")) {
                            Picker(L10n.t("卡片语言", "Card Language"), selection: $options.language) {
                                ForEach(SOTDShareLanguage.allCases) { language in
                                    Text(language.label).tag(language)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                        }

                        // 3. 隐私与细节
                        controlBlock(title: L10n.t("隐私与细节", "Privacy & Details")) {
                            Toggle(
                                L10n.t("显示个人自由备注", "Show Personal Notes"),
                                isOn: $options.includeFreeNote
                            )
                            .toggleStyle(.checkbox)
                            .disabled(currentPayload.freeNote.isEmpty)

                            if currentPayload.freeNote.isEmpty {
                                Text(L10n.t("本篇日记暂无自由备注", "No personal note in this entry"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 20)
                            } else if !options.includeFreeNote {
                                Text(L10n.t("默认隐藏备注以保护隐私，勾选后实时显示", "Hidden by default for privacy; toggle to include"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 20)
                            }

                            Toggle(
                                L10n.t("显示刮剃间隔", "Show Shave Interval"),
                                isOn: $options.includeShaveInterval
                            )
                            .toggleStyle(.checkbox)
                            .disabled(currentPayload.intervalText == nil)
                        }

                        // 照片切换（仅当该日记有挂载照片时展示）
                        if !orderedHashes.isEmpty || options.selectedPhotoHash != nil {
                            controlBlock(title: L10n.t("配图选择", "Photo")) {
                                Toggle(
                                    L10n.t("纯文字排版（不放照片）", "Text-Only Editorial Layout"),
                                    isOn: $options.forceTextOnly
                                )
                                .toggleStyle(.checkbox)

                                if !options.forceTextOnly {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 8) {
                                            ForEach(Array(orderedHashes.enumerated()), id: \.element) { idx, hash in
                                                let selected = activePhotoHash == hash
                                                let isCover = hash == coverHash
                                                Button {
                                                    options.selectedPhotoHash = hash
                                                } label: {
                                                    StoredPhotoThumbnailLoader(hash: hash, pixels: 140) { state in
                                                        ZStack(alignment: .topLeading) {
                                                            Color.clear
                                                                .frame(width: 58, height: 58)
                                                                .overlay {
                                                                    switch state {
                                                                    case .ready(let cg):
                                                                        Image(decorative: cg, scale: 1.0)
                                                                            .resizable()
                                                                            .scaledToFill()
                                                                    case .loading:
                                                                        ProgressView().controlSize(.mini)
                                                                    case .pendingSync:
                                                                        Image(systemName: "icloud.and.arrow.down")
                                                                            .foregroundStyle(ShaveTheme.amber)
                                                                    }
                                                                }
                                                                .clipped()
                                                            if isCover {
                                                                Image(systemName: "star.fill")
                                                                    .font(.system(size: 8.5))
                                                                    .foregroundStyle(.white)
                                                                    .padding(3)
                                                                    .background(Circle().fill(Color.black.opacity(0.65)))
                                                                    .padding(3)
                                                            }
                                                        }
                                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                        .overlay(
                                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                                .stroke(selected ? ShaveTheme.accent : ShaveTheme.cardBorder(scheme), lineWidth: selected ? 2 : 1)
                                                        )
                                                    }
                                                }
                                                .buttonStyle(.plain)
                                                .help(isCover ? L10n.t("主图 (#\(idx + 1))", "Cover (#\(idx + 1))") : L10n.t("照片 #\(idx + 1)", "Photo #\(idx + 1)"))
                                                .accessibilityLabel(isCover ? L10n.t("主图", "Cover") : L10n.t("第 \(idx + 1) 张照片", "Photo \(idx + 1)"))
                                                .accessibilityAddTraits(selected ? .isSelected : [])
                                            }
                                        }
                                        .padding(.vertical, 2)
                                    }
                                }
                            }
                        }

                        // 照片待同步提示条 + 切换纯文字排版
                        if photoLoadFailed {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: "icloud.and.arrow.down")
                                        .foregroundStyle(ShaveTheme.amberInk(scheme))
                                    Text(photoRequest == .unavailable
                                         ? L10n.t("所选照片已移除", "Selected Photo Was Removed")
                                         : L10n.t("所选照片暂不可用", "Selected Photo Unavailable"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(ShaveTheme.amberInk(scheme))
                                }
                                Text(photoRequest == .unavailable
                                     ? L10n.t("请选择另一张照片，或明确切换到纯文字版。", "Choose another photo or explicitly switch to the text-only layout.")
                                     : L10n.t("所选照片未能载入。可重试云盘同步、改选另一张照片，或切换纯文字版。", "The selected photo could not load. Retry sync, choose another photo, or switch to text-only."))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    Button {
                                        Task { await store.retryPhotoSync() }
                                    } label: {
                                        Label(L10n.t("重试同步", "Retry Sync"), systemImage: "arrow.triangle.2.circlepath")
                                            .font(.system(size: 11.5))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(store.isCloudSyncing || photoRequest == .unavailable)

                                    Button {
                                        options.forceTextOnly = true
                                    } label: {
                                        Text(L10n.t("切为纯排版导出", "Use Text-Only"))
                                            .font(.system(size: 11.5, weight: .medium))
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(ShaveTheme.accent)
                                    .controlSize(.small)
                                }
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.amber.opacity(0.10)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ShaveTheme.amber.opacity(0.38), lineWidth: 1))
                        }

                        if let statusBanner {
                            Label(statusBanner, systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(ShaveTheme.forestInk(scheme))
                        }
                    }
                    .padding(18)
                }
                .frame(width: 300)
                .background(ShaveTheme.cardBackground(scheme))
            }

            Divider()

            // 底栏操作：复制图片 & 保存 PNG（与预览共用同一份 2× ImageRenderer 结果）
            HStack(spacing: 12) {
                Button(L10n.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    copyRenderedImage()
                } label: {
                    Label(L10n.t("复制图片", "Copy Image"), systemImage: "doc.on.doc")
                        .font(.system(size: 13.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(renderedCard == nil)

                Button {
                    saveRenderedPNG()
                } label: {
                    Label(L10n.t("保存 PNG", "Save PNG"), systemImage: "square.and.arrow.down")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(ShaveTheme.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(renderedCard == nil)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 780, idealWidth: idealW, maxWidth: .infinity,
               minHeight: 560, idealHeight: idealH, maxHeight: .infinity)
        .onAppear {
            options.selectedPhotoHash = coverHash ?? orderedHashes.first
            options.theme = (scheme == .dark) ? .darkFilm : .lightPaper
        }
        .task(id: photoRequest) { [request = photoRequest] in
            await loadSelectedPhotoAndRender(request)
        }
        .onChange(of: renderKey) { _, _ in
            statusBanner = nil
            rerenderCard()
        }
    }

    private var previewPane: some View {
        GeometryReader { viewport in
            Group {
                if let card = renderedCard {
                    let size = Self.previewSize(for: card.plan.canvasSize, in: viewport.size)
                    Image(nsImage: card.nsImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size.width, height: size.height)
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.45 : 0.16), radius: 18, y: 8)
                } else if photoLoadFailed {
                    ContentUnavailableView(
                        L10n.t("配图未就绪", "Photo Not Ready"),
                        systemImage: "photo.badge.exclamationmark",
                        description: Text(L10n.t("右侧可改选照片或切换纯文字版。", "Choose another photo or switch to text-only."))
                    )
                } else if failedRenderKey == renderKey {
                    ContentUnavailableView {
                        Label(L10n.t("分享图生成失败", "Could Not Render Share Card"), systemImage: "photo.badge.exclamationmark")
                    } actions: {
                        Button(L10n.t("重试生成", "Retry Rendering")) { rerenderCard() }
                    }
                } else {
                    ProgressView(L10n.t("正在生成分享图", "Preparing Share Card"))
                        .controlSize(.regular)
                }
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
        }
    }

    static func previewSize(for canvas: CGSize, in viewport: CGSize) -> CGSize {
        guard canvas.width > 0, canvas.height > 0 else { return .zero }
        let margin: CGFloat = 28
        let availableWidth = max(0, viewport.width - margin * 2)
        let availableHeight = max(0, viewport.height - margin * 2)
        let scale = min(1, availableWidth / canvas.width, availableHeight / canvas.height)
        return CGSize(width: canvas.width * scale, height: canvas.height * scale)
    }

    private func controlBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    @MainActor
    private func loadSelectedPhotoAndRender(_ request: SOTDSharePhotoRequest) async {
        guard !Task.isCancelled, request == photoRequest else { return }
        guard case .photo(let hash, _) = request else {
            photoLoad = nil
            rerenderCard()
            return
        }
        // Clear a previous result while the exact requested image is being fetched.
        photoLoad = nil
        renderedSnapshot = nil
        let image = try? await store.photoStorage.fullImage(hash: hash)
        guard !Task.isCancelled, request == photoRequest else { return }
        photoLoad = SOTDSharePhotoLoad(request: request, image: image)
        rerenderCard()
    }

    @MainActor
    private func rerenderCard() {
        let key = renderKey
        guard key.request.canRender(loaded: photoLoad?.request, hasImage: photoLoad?.image != nil) else {
            renderedSnapshot = nil
            return
        }
        if renderedSnapshot?.key == key { return }
        let photoImage = key.request == .textOnly ? nil : photoLoad?.image
        let card = SOTDShareCardRenderer.render(payload: key.payload, photoImage: photoImage, options: key.options)
        failedRenderKey = card == nil ? key : nil
        renderedSnapshot = card.map { SOTDShareRenderSnapshot(key: key, card: $0) }
    }

    private func copyRenderedImage() {
        guard let card = renderedCard else { return }
        let pb = NSPasteboard.general
        let item = NSPasteboardItem()
        guard item.setData(card.pngData, forType: .png) else { return }
        pb.clearContents()
        guard pb.writeObjects([item]) else {
            store.showToast(L10n.t("复制图片失败", "Could not copy the image"), isLoading: false)
            return
        }
        statusBanner = L10n.t("已复制 2× 分享图到剪贴板", "Copied 2× share image to clipboard")
        store.showToast(L10n.t("已复制 SOTD 分享图到剪贴板", "SOTD share image copied to clipboard"), isLoading: false)
    }

    private func saveRenderedPNG() {
        guard let card = renderedCard else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "SOTD_\(entry.date).png"
        panel.canCreateDirectories = true
        panel.title = L10n.t("保存 SOTD 分享图 (PNG)", "Save SOTD Share Card (PNG)")

        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try card.pngData.write(to: url, options: .atomic)
            statusBanner = L10n.t("已保存：\(url.lastPathComponent)", "Saved: \(url.lastPathComponent)")
            store.showToast(L10n.t("已保存分享图：\(url.lastPathComponent)", "Saved share card: \(url.lastPathComponent)"), isLoading: false)
        } catch {
            store.showToast(L10n.t("保存失败：\(error.localizedDescription)", "Save failed: \(error.localizedDescription)"), isLoading: false)
        }
    }
}
