import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 杂志风 SOTD 分享图预览与导出弹窗

struct SOTDShareSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    let entry: JournalEntry

    @State private var options = SOTDShareCardOptions()
    @State private var loadedPhotoImage: CGImage? = nil
    @State private var photoLoadFailed: Bool = false
    @State private var isLoadingPhoto: Bool = false
    @State private var renderedCard: SOTDShareRenderedCard? = nil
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

    private var activePhotoHash: String? {
        guard !options.forceTextOnly else { return nil }
        if let selected = options.selectedPhotoHash, orderedHashes.contains(selected) {
            return selected
        }
        return coverHash ?? orderedHashes.first
    }

    private var payload: SOTDShareCardPayload {
        SOTDShareCardPayload.make(from: entry, store: store)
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

                        // 2. 画幅
                        controlBlock(title: L10n.t("画幅比例", "Canvas Aspect")) {
                            Picker("Aspect", selection: $options.aspect) {
                                ForEach(SOTDShareAspect.allCases) { a in
                                    Text(a.displayName).tag(a)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()

                            Text(
                                options.aspect == .xiaohongshu3x4
                                    ? L10n.t("固定 540 × 720 pt，2× 导出 1080 × 1440 px 竖版", "Fixed 540 × 720 pt (1080 × 1440 px @ 2×)")
                                    : L10n.t("根据照片方向与装备行数自适应完整排版", "Adapts cleanly to photo orientation and full gear list")
                            )
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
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
                        if !orderedHashes.isEmpty {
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
                                            }
                                        }
                                        .padding(.vertical, 2)
                                    }
                                }
                            }
                        }

                        // 照片待同步提示条 + 切换纯文字排版
                        if photoLoadFailed && !options.forceTextOnly && activePhotoHash != nil {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: "icloud.and.arrow.down")
                                        .foregroundStyle(ShaveTheme.amber)
                                    Text(L10n.t("所选照片待同步", "Selected Photo Pending Sync"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(ShaveTheme.amber)
                                }
                                Text(L10n.t("本机暂缺该照片原件，可先重试云盘同步，或直接切换为纯文字杂志排版导出。", "This photo hasn't synced locally yet. Retry sync or switch to text-only editorial layout."))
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
                                    .disabled(store.isCloudSyncing)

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

                        // 小红书 3:4 防溢出降级提示 + 一键切自动适配
                        if let plan = renderedCard?.plan, options.aspect == .xiaohongshu3x4, plan.degradationTier != .none {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: plan.foldedGearCount > 0 ? "exclamationmark.triangle.fill" : "sparkles")
                                        .foregroundStyle(plan.foldedGearCount > 0 ? ShaveTheme.amber : ShaveTheme.accent)
                                    Text(
                                        plan.foldedGearCount > 0
                                            ? L10n.t("3:4 竖版已折叠 \(plan.foldedGearCount) 项装备", "3:4 Folded \(plan.foldedGearCount) Gear Item(s)")
                                            : (plan.degradationTier == .omitSecondarySpecs
                                                ? L10n.t("3:4 竖版已自动精简次要规格", "3:4 Compacted Secondary Specs")
                                                : L10n.t("3:4 竖版已自动收紧留白与照片高度", "3:4 Compacted Spacing & Photo"))
                                    )
                                    .font(.system(size: 12.5, weight: .semibold))
                                }

                                if plan.foldedGearCount > 0 || plan.noteWasTruncated {
                                    Text(L10n.t("内容较多，已自动适配 3:4 固定画幅防截断。切换到「自动适配」即可导出无折叠完整版。", "Overflow prevented for fixed 3:4 frame. Switch to Auto Fit for the complete unfolded card."))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                }

                                Button {
                                    options.aspect = .autoFit
                                } label: {
                                    Label(L10n.t("切至「自动适配」看完整版", "Switch to Auto Fit (Full)"), systemImage: "arrow.up.left.and.arrow.down.right")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.subtleSurface(scheme)))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1))
                        }

                        if let statusBanner {
                            Label(statusBanner, systemImage: "checkmark.circle.fill")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(ShaveTheme.forest)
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
            rerenderCard()
        }
        .task(id: "\(activePhotoHash ?? "")|\(store.photoReloadToken)") {
            await loadSelectedPhotoAndRender()
        }
        .onChange(of: options) { _, _ in
            statusBanner = nil
            rerenderCard()
        }
    }

    private var previewPane: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack {
                if isLoadingPhoto && renderedCard == nil {
                    ProgressView()
                        .controlSize(.large)
                        .padding(60)
                } else if let card = renderedCard {
                    Image(nsImage: card.nsImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: min(640, card.plan.canvasSize.width), maxHeight: 680)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.45 : 0.16), radius: 18, y: 8)
                        .padding(28)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func controlBlock<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func loadSelectedPhotoAndRender() async {
        guard let hash = activePhotoHash else {
            loadedPhotoImage = nil
            photoLoadFailed = false
            isLoadingPhoto = false
            rerenderCard()
            return
        }

        isLoadingPhoto = true
        photoLoadFailed = false
        do {
            let img = try await store.photoStorage.fullImage(hash: hash)
            guard !Task.isCancelled else { return }
            loadedPhotoImage = img
            photoLoadFailed = false
            isLoadingPhoto = false
            rerenderCard()
        } catch {
            guard !Task.isCancelled else { return }
            loadedPhotoImage = nil
            photoLoadFailed = true
            isLoadingPhoto = false
            rerenderCard()
        }
    }

    private func rerenderCard() {
        renderedCard = SOTDShareCardRenderer.render(
            payload: payload,
            photoImage: loadedPhotoImage,
            options: options
        )
    }

    private func copyRenderedImage() {
        guard let card = renderedCard else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(card.pngData, forType: .png)
        pb.writeObjects([card.nsImage])
        statusBanner = L10n.t("已复制 2× 分享图到剪贴板", "Copied 2× share image to clipboard")
        store.showToast(L10n.t("已复制 SOTD 分享图到剪贴板", "SOTD share image copied to clipboard"), isLoading: false)
    }

    private func saveRenderedPNG() {
        guard let card = renderedCard else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let aspectSuffix = options.aspect == .xiaohongshu3x4 ? "_3x4" : ""
        panel.nameFieldStringValue = "SOTD_\(entry.date)\(aspectSuffix).png"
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
