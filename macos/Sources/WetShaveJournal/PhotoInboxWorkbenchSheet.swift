import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - PhotoInbox 批量配图「连连看」工作台弹窗

struct PhotoInboxWorkbenchSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @StateObject private var engine: PhotoInboxMatcherEngine

    @State private var filter: WorkbenchFilter = .active
    @State private var sortByConfidence: Bool = false
    @State private var selectedItemID: String? = nil
    @State private var pickerItemID: String? = nil
    @State private var isDropTargeted: Bool = false
    @State private var isEnqueuing: Bool = false
    @State private var bannerMessage: String? = nil
    @State private var bannerIsError: Bool = false
    @State private var lightboxPresentation: PhotoLightboxPresentation? = nil
    @State private var keyMonitor: Any? = nil

    init(dataDirectoryURL: URL, photoStorage: PhotoStorageService) {
        let service = PhotoInboxService(dataDirectoryURL: dataDirectoryURL, photoStorage: photoStorage)
        _engine = StateObject(wrappedValue: PhotoInboxMatcherEngine(service: service))
    }

    private enum WorkbenchFilter: String, CaseIterable, Identifiable {
        case active
        case needsReview
        case confirmed
        case pendingArchive
        case skipped
        case archived
        case all

        var id: String { rawValue }

        var title: String {
            switch self {
            case .active: return L10n.t("待处理", "Active")
            case .needsReview: return L10n.t("待复核", "Needs Review")
            case .confirmed: return L10n.t("已确认", "Confirmed")
            case .pendingArchive: return L10n.t("待归档", "Pending Archive")
            case .skipped: return L10n.t("已跳过", "Skipped")
            case .archived: return L10n.t("已归档", "Archived")
            case .all: return L10n.t("全部", "All")
            }
        }
    }

    private var allGearItems: [GearItem] {
        GearCategory.allCases.flatMap { store.gearItems(for: $0) }
    }

    private var filteredItems: [PhotoInboxItem] {
        let base = engine.state.items.filter { item in
            switch filter {
            case .active:
                return !item.status.isFinished
            case .needsReview:
                return item.status == .needsReview || item.status == .pending || item.status == .recognizing || item.status == .failed
            case .confirmed:
                return item.status == .confirmed
            case .pendingArchive:
                return item.status == .boundPendingArchive
            case .skipped:
                return item.status == .skipped
            case .archived:
                return item.status == .archived
            case .all:
                return true
            }
        }
        guard sortByConfidence else { return base }
        return base.sorted { lhs, rhs in
            let lc = lhs.suggestion?.confidence ?? -1
            let rc = rhs.suggestion?.confidence ?? -1
            if lc != rc { return lc > rc }
            return lhs.enqueuedAt < rhs.enqueuedAt
        }
    }

    private var pendingCount: Int {
        engine.state.items.filter { $0.status == .pending || $0.status == .recognizing }.count
    }

    private var needsReviewCount: Int {
        engine.state.items.filter { $0.status == .needsReview }.count
    }

    private var confirmedCount: Int {
        engine.state.items.filter { $0.status == .confirmed }.count
    }

    private var pendingArchiveCount: Int {
        engine.state.items.filter { $0.status == .boundPendingArchive }.count
    }

    private var failedCount: Int {
        engine.state.items.filter { $0.status == .failed }.count
    }

    private var finishedCount: Int {
        engine.state.items.filter { $0.status.isFinished }.count
    }

    private var canStartRecognition: Bool {
        pendingCount > 0 || failedCount > 0
    }

    var body: some View {
        let _ = store.language
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let idealW = min(1140, max(900, screenFrame.width - 140))
        let idealH = min(800, max(620, screenFrame.height - 120))

        VStack(spacing: 0) {
            headerSection
            Divider()
            filterBarSection
            Divider()
            mainListSection
            Divider()
            footerShortcutBar
        }
        .background(ShaveTheme.canvasBackground(scheme))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? ShaveTheme.accent : Color.clear,
                    style: StrokeStyle(lineWidth: 2.5, dash: [8, 5])
                )
                .padding(6)
                .allowsHitTesting(false)
        )
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
            handleDroppedPhotos(providers: providers)
        }
        .frame(minWidth: 880, idealWidth: idealW, maxWidth: .infinity,
               minHeight: 580, idealHeight: idealH, maxHeight: .infinity)
        .onAppear {
            engine.reloadFromDisk()
            rescanInbox(silentIfEmpty: true)
            selectFirstVisibleIfNeeded()
            installKeyboardShortcuts()
        }
        .onDisappear {
            removeKeyboardShortcuts()
            engine.cancelAndResetInFlight()
        }
        .sheet(item: $lightboxPresentation) { presentation in
            PhotoLightboxView(presentation: presentation)
                .environmentObject(store)
        }
    }

    // MARK: - 顶部标题、进度统计与主操作栏

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(systemName: "photo.stack")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(ShaveTheme.accent)
                        Text(L10n.t("批量配图工作台 (PhotoInbox)", "Batch Photo Workbench (PhotoInbox)"))
                            .font(.system(size: 19, weight: .bold))
                    }
                    Text(L10n.t(
                        "本地 Vision OCR 初筛 + 2×3 编号联系表 AI 识别 + 人工复核连连看（仅对 PhotoInbox 原件自动归档）",
                        "Local Vision OCR + 2×3 contact-sheet AI + manual review (only PhotoInbox originals are archived)"
                    ))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                // 队列进度统计胶囊
                HStack(spacing: 6) {
                    TagPill(text: L10n.t("待识别 \(pendingCount)", "Pending \(pendingCount)"), neutral: true)
                    TagPill(text: L10n.t("待复核 \(needsReviewCount)", "Review \(needsReviewCount)"), color: ShaveTheme.accent)
                    TagPill(text: L10n.t("已确认 \(confirmedCount)", "Confirmed \(confirmedCount)"), color: ShaveTheme.forest)
                    if pendingArchiveCount > 0 {
                        TagPill(text: L10n.t("待归档 \(pendingArchiveCount)", "Archive \(pendingArchiveCount)"), color: ShaveTheme.amber, filled: true)
                    }
                    if failedCount > 0 {
                        TagPill(text: L10n.t("失败 \(failedCount)", "Failed \(failedCount)"), color: ShaveTheme.crimson)
                    }
                }
            }

            HStack(spacing: 8) {
                Button {
                    openInboxFolder()
                } label: {
                    Label(L10n.t("打开收件箱文件夹", "Open PhotoInbox"), systemImage: "folder")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)

                Button {
                    rescanInbox(silentIfEmpty: false)
                } label: {
                    Label(L10n.t("扫描收件箱", "Scan Inbox"), systemImage: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(isEnqueuing)

                Button {
                    pickDroppedPhotos()
                } label: {
                    Label(L10n.t("添加图片", "Add Photos"), systemImage: "photo.badge.plus")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .disabled(isEnqueuing)

                if engine.isRunning {
                    Button {
                        engine.pause()
                    } label: {
                        Label(L10n.t("暂停", "Pause"), systemImage: "pause.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ShaveTheme.amber)
                } else {
                    Button {
                        startRecognition()
                    } label: {
                        Label(
                            engine.isPaused
                                ? L10n.t("继续识别", "Resume")
                                : (store.aiConfig.isReady ? L10n.t("开始识别", "Start Matching") : L10n.t("本地 OCR 初筛", "Run Local OCR")),
                            systemImage: "sparkles"
                        )
                        .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canStartRecognition || isEnqueuing)
                }

                if pendingArchiveCount > 0 {
                    Button {
                        retryAllPendingArchives()
                    } label: {
                        Label(L10n.t("重试归档 (\(pendingArchiveCount))", "Retry Archive (\(pendingArchiveCount))"), systemImage: "archivebox.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ShaveTheme.amber)
                }

                Spacer(minLength: 8)

                Button {
                    commitConfirmed()
                } label: {
                    Label(
                        L10n.t("一键提交选中项 (\(confirmedCount))", "Commit Confirmed (\(confirmedCount))"),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(ShaveTheme.accent)
                .disabled(confirmedCount == 0 || store.isReadOnlyProtected || engine.isRunning)

                Button(L10n.t("关闭", "Close")) {
                    dismiss()
                }
                .buttonStyle(.bordered)
            }

            if engine.isRunning || !engine.liveStatusText.isEmpty || bannerMessage != nil || engine.lastFatalErrorMessage != nil {
                HStack(spacing: 8) {
                    if engine.isRunning || isEnqueuing {
                        ProgressView().controlSize(.small)
                    } else if bannerIsError || engine.lastFatalErrorMessage != nil {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(ShaveTheme.crimson)
                    } else {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(ShaveTheme.accent)
                    }
                    Text(bannerMessage ?? engine.lastFatalErrorMessage ?? engine.liveStatusText)
                        .font(.system(size: 12.5))
                        .foregroundStyle((bannerIsError || engine.lastFatalErrorMessage != nil) ? ShaveTheme.crimson : .secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ShaveTheme.subtleSurface(scheme)))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(ShaveTheme.cardBackground(scheme))
    }

    // MARK: - 筛选条

    private var filterBarSection: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(WorkbenchFilter.allCases) { tab in
                        let active = filter == tab
                        Button {
                            filter = tab
                            selectFirstVisibleIfNeeded()
                        } label: {
                            Text(tab.title)
                                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(active ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme)))
                                .foregroundStyle(active ? ShaveTheme.accent : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 8)

            Toggle(L10n.t("按置信度参考排序", "Sort by Advisory Confidence"), isOn: $sortByConfidence)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            if finishedCount > 0 {
                Button {
                    engine.clearFinishedItems()
                    selectFirstVisibleIfNeeded()
                } label: {
                    Text(L10n.t("清理已完成 (\(finishedCount))", "Clear Finished (\(finishedCount))"))
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 9)
    }

    // MARK: - 主体连连看列表

    @ViewBuilder
    private var mainListSection: some View {
        let rows = filteredItems
        if rows.isEmpty {
            VStack(spacing: 14) {
                Spacer(minLength: 0)
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 40))
                    .foregroundStyle(.tertiary)
                Text(
                    engine.state.items.isEmpty
                        ? L10n.t("收件箱队列为空", "PhotoInbox Queue Is Empty")
                        : L10n.t("当前筛选下没有照片", "No Photos in This Filter")
                )
                .font(.system(size: 16, weight: .semibold))
                Text(
                    engine.state.items.isEmpty
                        ? L10n.t("将器材照片放入 PhotoInbox 文件夹并扫描，或直接拖入多张图片到本窗口开始批量配图", "Drop photos here or place them into PhotoInbox/ and scan to begin batch matching.")
                        : L10n.t("切换上方状态标签查看其他队列项", "Switch filter tabs above to view other items.")
                )
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button {
                        openInboxFolder()
                    } label: {
                        Label(L10n.t("打开 PhotoInbox 文件夹", "Open PhotoInbox Folder"), systemImage: "folder")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        pickDroppedPhotos()
                    } label: {
                        Label(L10n.t("添加图片", "Add Photos"), systemImage: "photo.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ShaveTheme.accent)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { idx, item in
                            PhotoInboxMatchRowView(
                                indexNumber: idx + 1,
                                item: item,
                                isSelected: selectedItemID == item.id,
                                isSingleReevaluating: engine.isSingleReevaluatingID == item.id,
                                isPickerPresented: Binding(
                                    get: { pickerItemID == item.id },
                                    set: { show in pickerItemID = show ? item.id : (pickerItemID == item.id ? nil : pickerItemID) }
                                ),
                                service: engine.service,
                                allGearItems: allGearItems,
                                onSelectRow: { selectedItemID = item.id },
                                onOpenLightbox: { openLightbox(for: item, displayNumber: idx + 1) },
                                onPickGear: { gear in
                                    engine.selectGear(gear, forItemID: item.id, autoConfirm: true)
                                    advanceFocusAfterAction(from: item.id)
                                },
                                onConfirm: {
                                    if engine.confirmItem(id: item.id) {
                                        advanceFocusAfterAction(from: item.id)
                                    }
                                },
                                onSkip: {
                                    engine.markSkipped(id: item.id)
                                    advanceFocusAfterAction(from: item.id)
                                },
                                onRestore: {
                                    engine.restoreToReview(id: item.id)
                                },
                                onReevaluateSingle: {
                                    Task {
                                        await engine.reevaluateSingleItem(
                                            id: item.id,
                                            allGearItems: allGearItems,
                                            photoAttachments: store.database.photoAttachments,
                                            aiConfig: store.aiConfig
                                        )
                                    }
                                },
                                onToggleReplaceCover: { replace in
                                    engine.setReplaceExistingCover(replace, forItemID: item.id)
                                },
                                onRetryArchive: {
                                    retryArchive(forItemID: item.id)
                                },
                                onAcknowledgeArchiveSkipped: {
                                    engine.acknowledgeArchiveSkipped(id: item.id)
                                },
                                onRemove: {
                                    engine.removeQueueItem(id: item.id)
                                    selectFirstVisibleIfNeeded()
                                }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(18)
                }
                .onChange(of: selectedItemID) { _, newID in
                    guard let newID else { return }
                    withAnimation(.easeInOut(duration: 0.16)) {
                        proxy.scrollTo(newID, anchor: .center)
                    }
                }
            }
        }
    }

    // MARK: - 底部快捷键提示栏

    private var footerShortcutBar: some View {
        HStack(spacing: 12) {
            Text(L10n.t(
                "快捷键：↑/↓ 切换 · Enter/Space 确认并下一张 · P 品牌▸型号改选 · S 跳过/非单品 · R 单图复判 · L 大图灯箱",
                "Shortcuts: ↑/↓ Navigate · Enter/Space Confirm & Next · P Pick Gear · S Skip · R Single AI Check · L Lightbox"
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            Spacer()

            Text(L10n.t("收件箱路径：PhotoInbox/", "Inbox: PhotoInbox/"))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(ShaveTheme.cardBackground(scheme))
    }

    // MARK: - 业务操作

    private func openInboxFolder() {
        do {
            try engine.service.ensureInboxDirectoryExists()
            NSWorkspace.shared.open(engine.service.inboxDirectoryURL)
        } catch {
            bannerIsError = true
            bannerMessage = error.localizedDescription
        }
    }

    private func rescanInbox(silentIfEmpty: Bool) {
        isEnqueuing = true
        let service = engine.service
        let currentState = engine.state
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<(PhotoInboxState, PhotoInboxScanSummary), Error> in
                do {
                    var next = currentState
                    let summary = try service.scanInboxDirectory(into: &next)
                    return .success((next, summary))
                } catch {
                    return .failure(error)
                }
            }.value
            await MainActor.run {
                isEnqueuing = false
                switch outcome {
                case .success(let (nextState, summary)):
                    engine.state = nextState
                    selectFirstVisibleIfNeeded()
                    if summary.addedCount > 0 {
                        bannerIsError = false
                        bannerMessage = L10n.t(
                            "已从 PhotoInbox/ 扫描入队 \(summary.addedCount) 张照片（点击「开始识别」启动 OCR/AI，也可直接手动配对）",
                            "Enqueued \(summary.addedCount) photo(s) from PhotoInbox/. Click Start Matching or assign manually."
                        )
                    } else if !silentIfEmpty {
                        bannerIsError = false
                        bannerMessage = L10n.t("PhotoInbox/ 中暂无新增待处理照片", "No new photos found in PhotoInbox/")
                    }
                case .failure(let error):
                    bannerIsError = true
                    bannerMessage = error.localizedDescription
                }
            }
        }
    }

    private func pickDroppedPhotos() {
        let urls = PhotoInputHelper.pickMultiplePhotoURLs(title: L10n.t("添加批量配图照片", "Add Photos to Workbench"))
        guard !urls.isEmpty else { return }
        enqueueURLsAsync(urls)
    }

    private func handleDroppedPhotos(providers: [NSItemProvider]) -> Bool {
        PhotoInputHelper.extractDroppedPayloads(from: providers) { payloads in
            Task { @MainActor in
                var urls: [URL] = []
                var dataItems: [(String, Data)] = []
                for (i, payload) in payloads.enumerated() {
                    switch payload {
                    case .fileURL(let url):
                        urls.append(url)
                    case .imageData(let data):
                        dataItems.append((L10n.t("拖入图片_\(i + 1).jpg", "Dropped_\(i + 1).jpg"), data))
                    }
                }
                if !urls.isEmpty {
                    enqueueURLsAsync(urls)
                }
                if !dataItems.isEmpty {
                    let summary = engine.enqueueImageData(dataItems)
                    if summary.addedCount > 0 {
                        bannerIsError = false
                        bannerMessage = L10n.t("已拖入 \(summary.addedCount) 张图片（外部拖入原件留在原处不动）", "Added \(summary.addedCount) dropped image(s) (originals stay untouched)")
                        selectFirstVisibleIfNeeded()
                    }
                }
            }
        }
    }

    private func enqueueURLsAsync(_ urls: [URL]) {
        isEnqueuing = true
        let service = engine.service
        let currentState = engine.state
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<(PhotoInboxState, PhotoInboxScanSummary), Error> in
                do {
                    var next = currentState
                    let summary = try service.enqueueFiles(urls, sourceKind: .dropped, into: &next)
                    return .success((next, summary))
                } catch {
                    return .failure(error)
                }
            }.value
            await MainActor.run {
                isEnqueuing = false
                switch outcome {
                case .success(let (nextState, summary)):
                    engine.state = nextState
                    selectFirstVisibleIfNeeded()
                    if summary.addedCount > 0 {
                        bannerIsError = false
                        bannerMessage = L10n.t(
                            "已入队 \(summary.addedCount) 张图片（外部拖入原件提交后保留在原位）",
                            "Added \(summary.addedCount) photo(s) (dropped originals remain in place)"
                        )
                    } else if summary.failedCount > 0 {
                        bannerIsError = true
                        bannerMessage = L10n.t("所选图片无法读取", "Could not read selected image file(s)")
                    } else if summary.skippedExistingCount > 0 {
                        bannerIsError = false
                        bannerMessage = L10n.t("所选图片已在当前队列中", "Selected photo(s) are already in the queue")
                    }
                case .failure(let error):
                    bannerIsError = true
                    bannerMessage = error.localizedDescription
                }
            }
        }
    }

    private func startRecognition() {
        bannerMessage = nil
        bannerIsError = false
        engine.startRecognition(
            allGearItems: allGearItems,
            photoAttachments: store.database.photoAttachments,
            aiConfig: store.aiConfig,
            includeFailed: true
        )
    }

    private func commitConfirmed() {
        bannerMessage = nil
        bannerIsError = false
        let summary = engine.service.commitConfirmedItems(in: &engine.state, store: store)

        if let err = summary.errorMessage {
            bannerIsError = true
            bannerMessage = err
            return
        }

        var partsZH: [String] = []
        var partsEN: [String] = []
        if summary.committedCount > 0 {
            partsZH.append("成功绑定 \(summary.committedCount) 张")
            partsEN.append("Bound \(summary.committedCount)")
        }
        if summary.archivedCount > 0 {
            partsZH.append("归档 \(summary.archivedCount) 份收件箱原件")
            partsEN.append("archived \(summary.archivedCount) inbox original(s)")
        }
        if summary.keptInPlaceCount > 0 {
            partsZH.append("\(summary.keptInPlaceCount) 份拖入原件保持原位")
            partsEN.append("\(summary.keptInPlaceCount) dropped original(s) untouched")
        }
        if summary.pendingArchiveCount > 0 {
            partsZH.append("\(summary.pendingArchiveCount) 份待归档（可独立重试）")
            partsEN.append("\(summary.pendingArchiveCount) pending archive")
        }
        if summary.demotedForReviewCount > 0 {
            partsZH.append("\(summary.demotedForReviewCount) 项因器材已合并/歧义退回复核")
            partsEN.append("\(summary.demotedForReviewCount) returned to review")
        }

        bannerIsError = summary.pendingArchiveCount > 0 || summary.demotedForReviewCount > 0
        bannerMessage = partsZH.isEmpty
            ? L10n.t("没有可提交的已确认项", "No confirmed items to commit")
            : L10n.t(partsZH.joined(separator: " · "), partsEN.joined(separator: " · "))

        if summary.committedCount > 0 {
            store.showToast(L10n.t("批量配图已绑定 \(summary.committedCount) 张照片", "Committed \(summary.committedCount) gear photo(s)"), isLoading: false)
        }
        selectFirstVisibleIfNeeded()
    }

    private func retryAllPendingArchives() {
        let summary = engine.service.retryPendingArchives(in: &engine.state)
        bannerIsError = summary.stillPendingCount > 0
        bannerMessage = L10n.t(
            "归档重试完成：成功 \(summary.archivedCount) 份，仍待归档 \(summary.stillPendingCount) 份",
            "Archive retry done: \(summary.archivedCount) archived, \(summary.stillPendingCount) still pending"
        )
    }

    private func retryArchive(forItemID id: String) {
        let summary = engine.service.retryPendingArchives(itemIDs: [id], in: &engine.state)
        bannerIsError = summary.stillPendingCount > 0
        bannerMessage = summary.archivedCount > 0
            ? L10n.t("已成功补归档至 PhotoInbox/已处理/", "Archived successfully to PhotoInbox/已处理/")
            : L10n.t("归档仍未完成，请查看该行失败原因后重试", "Archive still pending — check row error message")
    }

    private func openLightbox(for item: PhotoInboxItem, displayNumber: Int) {
        let rows = filteredItems
        let initialIdx = rows.firstIndex(where: { $0.id == item.id }) ?? 0
        let lightboxItems: [LightboxPhotoItem] = rows.map { row in
            if let data = try? engine.service.managedPhotoData(hash: row.managedPhotoHash) {
                return LightboxPhotoItem(
                    id: "\(row.id)-\(row.managedPhotoHash)",
                    source: .staged(hash: row.managedPhotoHash, jpegData: data),
                    isCover: row.replaceExistingCover
                )
            }
            return LightboxPhotoItem(
                id: "\(row.id)-\(row.managedPhotoHash)",
                source: .stored(hash: row.managedPhotoHash),
                isCover: row.replaceExistingCover
            )
        }
        lightboxPresentation = PhotoLightboxPresentation(
            items: lightboxItems,
            initialIndex: initialIdx,
            title: "#\(displayNumber) · \(item.originalFilename)"
        )
    }

    // MARK: - 焦点与键盘快捷键

    private func selectFirstVisibleIfNeeded() {
        let rows = filteredItems
        if let cur = selectedItemID, rows.contains(where: { $0.id == cur }) {
            return
        }
        selectedItemID = rows.first?.id
    }

    private func advanceFocusAfterAction(from itemID: String) {
        let rows = filteredItems
        guard !rows.isEmpty else {
            selectedItemID = nil
            return
        }
        if let idx = rows.firstIndex(where: { $0.id == itemID }) {
            let tail = rows.dropFirst(idx + 1)
            if let nextReview = tail.first(where: { $0.status == .needsReview || $0.status == .pending }) {
                selectedItemID = nextReview.id
                return
            }
            if idx + 1 < rows.count {
                selectedItemID = rows[idx + 1].id
                return
            }
        }
        if let anyReview = rows.first(where: { $0.status == .needsReview || $0.status == .pending }) {
            selectedItemID = anyReview.id
        } else {
            selectedItemID = rows.first?.id
        }
    }

    private func moveSelection(delta: Int) {
        let rows = filteredItems
        guard !rows.isEmpty else { return }
        guard let cur = selectedItemID, let idx = rows.firstIndex(where: { $0.id == cur }) else {
            selectedItemID = rows.first?.id
            return
        }
        let next = min(rows.count - 1, max(0, idx + delta))
        selectedItemID = rows[next].id
    }

    private func installKeyboardShortcuts() {
        removeKeyboardShortcuts()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard lightboxPresentation == nil, pickerItemID == nil else { return event }
            if NSApp.keyWindow?.firstResponder is NSTextView { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !flags.contains(.command), !flags.contains(.option), !flags.contains(.control) else {
                return event
            }

            let rows = filteredItems
            guard !rows.isEmpty else { return event }

            switch event.keyCode {
            case 126: // Up
                moveSelection(delta: -1)
                return nil
            case 125: // Down
                moveSelection(delta: 1)
                return nil
            case 36, 76, 49: // Return / Enter / Space -> Confirm active row
                if let activeID = selectedItemID,
                   let activeItem = rows.first(where: { $0.id == activeID }) {
                    if activeItem.effectiveSelection != nil && !activeItem.status.isFinished && activeItem.status != .boundPendingArchive {
                        if engine.confirmItem(id: activeID) {
                            advanceFocusAfterAction(from: activeID)
                        }
                    } else if activeItem.status == .needsReview || activeItem.status == .pending {
                        pickerItemID = activeID
                    }
                    return nil
                }
            default:
                break
            }

            let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
            guard let activeID = selectedItemID,
                  let activeIndex = rows.firstIndex(where: { $0.id == activeID }) else {
                return event
            }
            let activeItem = rows[activeIndex]

            switch ch {
            case "j":
                moveSelection(delta: 1)
                return nil
            case "k":
                moveSelection(delta: -1)
                return nil
            case "s":
                if !activeItem.status.isFinished && activeItem.status != .boundPendingArchive {
                    engine.markSkipped(id: activeID)
                    advanceFocusAfterAction(from: activeID)
                }
                return nil
            case "p":
                if !activeItem.status.isFinished && activeItem.status != .boundPendingArchive {
                    pickerItemID = activeID
                }
                return nil
            case "r":
                if store.aiConfig.isReady && !activeItem.status.isFinished && activeItem.status != .boundPendingArchive {
                    Task {
                        await engine.reevaluateSingleItem(
                            id: activeID,
                            allGearItems: allGearItems,
                            photoAttachments: store.database.photoAttachments,
                            aiConfig: store.aiConfig
                        )
                    }
                }
                return nil
            case "l":
                openLightbox(for: activeItem, displayNumber: activeIndex + 1)
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyboardShortcuts() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}

// MARK: - 单行连连看卡片

private struct PhotoInboxMatchRowView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let indexNumber: Int
    let item: PhotoInboxItem
    let isSelected: Bool
    let isSingleReevaluating: Bool
    @Binding var isPickerPresented: Bool
    let service: PhotoInboxService
    let allGearItems: [GearItem]

    let onSelectRow: () -> Void
    let onOpenLightbox: () -> Void
    let onPickGear: (GearItem) -> Void
    let onConfirm: () -> Void
    let onSkip: () -> Void
    let onRestore: () -> Void
    let onReevaluateSingle: () -> Void
    let onToggleReplaceCover: (Bool) -> Void
    let onRetryArchive: () -> Void
    let onAcknowledgeArchiveSkipped: () -> Void
    let onRemove: () -> Void

    @State private var thumbnail: CGImage? = nil

    private var statusColor: Color {
        switch item.status {
        case .pending: return .secondary
        case .recognizing: return ShaveTheme.accent
        case .needsReview: return ShaveTheme.accent
        case .confirmed: return ShaveTheme.forest
        case .skipped: return .secondary
        case .boundPendingArchive: return ShaveTheme.amber
        case .failed: return ShaveTheme.crimson
        case .archived: return ShaveTheme.forest
        }
    }

    private var resolvedLiveGear: GearItem? {
        guard let sel = item.effectiveSelection else { return nil }
        let items = store.gearItems(for: sel.category)
        if let exact = items.first(where: { $0.id == sel.gearID }) {
            return exact
        }
        let keySet = Set(sel.rawKeys)
        return items.first(where: { !keySet.isDisjoint(with: $0.rawKeys) })
    }

    private var targetAlreadyHasCover: Bool {
        guard let live = resolvedLiveGear else { return false }
        return store.gearCoverPhotoHash(for: live) != nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            // 左侧：带编号的清晰照片 + 来源与文件名
            VStack(alignment: .leading, spacing: 6) {
                Button(action: onOpenLightbox) {
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .frame(width: 122, height: 122)
                            .overlay {
                                if let cg = thumbnail ?? service.cachedPreviewThumbnail(hash: item.managedPhotoHash, pixels: 260) {
                                    Image(decorative: cg, scale: 1.0)
                                        .resizable()
                                        .interpolation(.high)
                                        .scaledToFill()
                                } else {
                                    ZStack {
                                        ShaveTheme.subtleSurface(scheme)
                                        ProgressView().controlSize(.small)
                                    }
                                }
                            }
                            .clipped()

                        Text("#\(indexNumber)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(ShaveTheme.accent))
                            .padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(L10n.t("点击打开灯箱查看大图 (L)", "Open in Lightbox (L)"))

                Text(item.originalFilename)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 122, alignment: .leading)
                    .help(item.originalPath.isEmpty ? item.originalFilename : item.originalPath)

                Text(item.sourceKind == .inbox
                     ? L10n.t("收件箱 · 将归档", "Inbox · Will Archive")
                     : L10n.t("拖入 · 原件不动", "Dropped · Stays Put"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            // 右侧：状态、AI/OCR 依据、统一品牌▸型号选择器与确认/跳过操作
            VStack(alignment: .leading, spacing: 10) {
                // 顶行：状态胶囊 + 来源胶囊 + 单图复判
                HStack(spacing: 8) {
                    if item.status == .recognizing || isSingleReevaluating {
                        ProgressView().controlSize(.small)
                    }
                    TagPill(
                        text: item.status.displayName,
                        color: statusColor,
                        filled: item.status == .confirmed || item.status == .boundPendingArchive
                    )
                    .fixedSize()

                    if let sug = item.suggestion {
                        TagPill(text: sug.source.displayName, neutral: true)
                            .fixedSize()
                        if let conf = sug.confidence {
                            TagPill(
                                text: L10n.t("参考 \(Int((conf * 100).rounded()))%", "Ref \(Int((conf * 100).rounded()))%"),
                                neutral: true
                            )
                            .fixedSize()
                            .help(L10n.t("模型自报置信度仅供排序参考，最终以人工复核为准", "Self-reported confidence is advisory only"))
                        }
                        if sug.needsSingleCheck {
                            TagPill(text: L10n.t("建议单图复判", "Single Check Advised"), color: ShaveTheme.amber)
                                .fixedSize()
                        }
                    }

                    Spacer(minLength: 4)

                    if store.aiConfig.isReady && !item.status.isFinished && item.status != .boundPendingArchive {
                        Button(action: onReevaluateSingle) {
                            HStack(spacing: 4) {
                                if isSingleReevaluating {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 11))
                                }
                                Text(L10n.t("单图复判", "Single Check"))
                                    .font(.system(size: 12, weight: .medium))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isSingleReevaluating || item.status == .recognizing)
                        .help(L10n.t("单独以高分辨率重判该图，适合小标签/近变体/多件同框 (R)", "Re-evaluate this single photo at high resolution (R)"))
                    }

                    if item.status != .boundPendingArchive {
                        Button(action: onRemove) {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("移出队列（不删除磁盘原件）", "Remove from queue (keeps file on disk)"))
                    }
                }

                // AI / OCR 依据说明
                if let sug = item.suggestion, !sug.reason.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: sug.isAbstain ? "questionmark.circle" : "text.magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(sug.isAbstain ? ShaveTheme.amber : .secondary)
                            .padding(.top, 1)
                        Text(sug.reason)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // 错误 / 退回复核 / 归档失败提示
                if let err = item.errorMessage, !err.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(item.status == .boundPendingArchive ? ShaveTheme.amber : ShaveTheme.crimson)
                            .padding(.top, 1)
                        Text(err)
                            .font(.system(size: 12))
                            .foregroundStyle(item.status == .boundPendingArchive ? ShaveTheme.amber : ShaveTheme.crimson)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // 统一「品牌 ▸ 型号」搜索选择器
                if !item.status.isFinished && item.status != .boundPendingArchive {
                    HStack(spacing: 10) {
                        Button {
                            onSelectRow()
                            isPickerPresented.toggle()
                        } label: {
                            HStack(spacing: 8) {
                                if let sel = item.effectiveSelection {
                                    BrandAvatarView(brand: sel.brand, size: 20, maxWidth: 30, category: sel.category)
                                    TagPill(text: sel.category.singularName, neutral: true)
                                        .fixedSize()
                                    Text("[\(L10n.brandDisplay(sel.brand))] \(sel.model.isEmpty ? sel.displayName : sel.model)")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    if item.manualSelection != nil {
                                        TagPill(text: L10n.t("已改选", "Manual"), color: ShaveTheme.accent)
                                            .fixedSize()
                                    }
                                } else {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.secondary)
                                    Text(L10n.t("选择目标器材（品牌 ▸ 型号搜索）...", "Select target gear (Brand ▸ Model)..."))
                                        .font(.system(size: 13))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(ShaveTheme.subtleSurface(scheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(isPickerPresented ? ShaveTheme.accent : ShaveTheme.cardBorder(scheme), lineWidth: 1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $isPickerPresented, arrowEdge: .bottom) {
                            PhotoInboxGearPickerPopover(
                                allItems: allGearItems,
                                selectedGearID: item.effectiveSelection?.gearID,
                                initialCategory: item.effectiveSelection?.category,
                                onSelect: { gear in
                                    isPickerPresented = false
                                    onPickGear(gear)
                                }
                            )
                        }
                    }

                    // 替换主图勾选（已有主图时默认追加） + 快捷确认/跳过操作
                    HStack(spacing: 10) {
                        if item.effectiveSelection != nil {
                            if targetAlreadyHasCover {
                                Toggle(
                                    L10n.t("替换现有主图（不勾则默认追加）", "Replace existing cover (unchecked appends)"),
                                    isOn: Binding(
                                        get: { item.replaceExistingCover },
                                        set: { onToggleReplaceCover($0) }
                                    )
                                )
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            } else {
                                Text(L10n.t("该器材暂无实拍图，提交后将设为封面主图", "No existing photo — will become cover"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        Spacer(minLength: 8)

                        if item.status == .confirmed {
                            Button(action: onRestore) {
                                Label(L10n.t("取消确认", "Unconfirm"), systemImage: "arrow.uturn.backward")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        } else {
                            Button(action: onConfirm) {
                                Label(L10n.t("确认", "Confirm"), systemImage: "checkmark")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ShaveTheme.forest)
                            .controlSize(.small)
                            .disabled(item.effectiveSelection == nil || item.status == .recognizing)
                        }

                        Button(action: onSkip) {
                            Label(L10n.t("跳过 / 非单品", "Skip"), systemImage: "forward.end")
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else if item.status == .boundPendingArchive {
                    HStack(spacing: 10) {
                        if let sel = item.effectiveSelection {
                            Text(L10n.t("已绑定至：\(sel.displayName)", "Bound to: \(sel.displayName)"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(action: onRetryArchive) {
                            Label(L10n.t("重试归档", "Retry Archive"), systemImage: "archivebox.fill")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ShaveTheme.amber)
                        .controlSize(.small)

                        Button(action: onAcknowledgeArchiveSkipped) {
                            Text(L10n.t("保持原位并完成", "Keep In Place"))
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 10) {
                        if let sel = item.effectiveSelection, item.status == .archived {
                            Text(L10n.t("已绑定至：\(sel.displayName)", "Bound to: \(sel.displayName)"))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            if let archived = item.archivedPath {
                                Text("→ \(URL(fileURLWithPath: archived).lastPathComponent)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        if item.status == .skipped {
                            Button(action: onRestore) {
                                Label(L10n.t("恢复复核", "Restore"), systemImage: "arrow.uturn.backward")
                                    .font(.system(size: 12))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(isSelected ? ShaveTheme.accentSoft.opacity(scheme == .dark ? 0.55 : 0.72) : ShaveTheme.cardBackground(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(
                    isSelected ? ShaveTheme.accent : ShaveTheme.cardBorder(scheme),
                    lineWidth: isSelected ? 1.6 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onTapGesture {
            onSelectRow()
        }
        .task(id: item.managedPhotoHash) {
            if let hit = service.cachedPreviewThumbnail(hash: item.managedPhotoHash, pixels: 260) {
                thumbnail = hit
            } else {
                thumbnail = await service.loadPreviewThumbnail(hash: item.managedPhotoHash, pixels: 260)
            }
        }
    }
}

// MARK: - 统一「品牌 ▸ 型号」搜索选择器 Popover

struct PhotoInboxGearPickerPopover: View {
    @Environment(\.colorScheme) private var scheme

    let allItems: [GearItem]
    let selectedGearID: String?
    var initialCategory: GearCategory? = nil
    let onSelect: (GearItem) -> Void

    @State private var searchText: String = ""
    @State private var selectedCategory: GearCategory? = nil
    @State private var expandedBrands: Set<String> = []
    @State private var hoveredID: String? = nil
    @FocusState private var isSearchFocused: Bool

    private var filteredItems: [GearItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allItems.filter { item in
            if let cat = selectedCategory, item.category != cat { return false }
            if q.isEmpty { return true }
            return item.brand.lowercased().contains(q)
                || L10n.brandDisplay(item.brand).lowercased().contains(q)
                || item.model.lowercased().contains(q)
                || item.name.lowercased().contains(q)
                || (item.handleBrand?.lowercased().contains(q) ?? false)
                || (item.gapOrSpec?.lowercased().contains(q) ?? false)
                || (item.material?.lowercased().contains(q) ?? false)
                || item.category.displayName.lowercased().contains(q)
        }
    }

    private var brandGroups: [BrandGroup] {
        GearOrdering.brandGroups(for: filteredItems, by: .usageCount, prioritizeActive: true)
    }

    var body: some View {
        let groups = brandGroups
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    TextField(L10n.t("搜索品牌、型号、材质、刀隙...", "Search brand, model, spec..."), text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .focused($isSearchFocused)
                        .onSubmit {
                            if filteredItems.count == 1, let only = filteredItems.first {
                                onSelect(only)
                            }
                        }
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(ShaveTheme.subtleSurface(scheme)))
                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        categoryChip(title: L10n.t("全部分类", "All"), active: selectedCategory == nil) {
                            selectedCategory = nil
                        }
                        ForEach(GearCategory.allCases) { cat in
                            categoryChip(title: cat.singularName, active: selectedCategory == cat) {
                                selectedCategory = (selectedCategory == cat) ? nil : cat
                            }
                        }
                    }
                }
            }
            .padding(12)

            Divider()

            if groups.isEmpty {
                VStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 24))
                        .foregroundStyle(.tertiary)
                    Text(L10n.t("无匹配器材", "No matching gear"))
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(groups) { group in
                            DisclosureGroup(isExpanded: Binding(
                                get: { searching || groups.count <= 4 || expandedBrands.contains(group.brand) },
                                set: { open in
                                    if open { expandedBrands.insert(group.brand) } else { expandedBrands.remove(group.brand) }
                                }
                            )) {
                                ForEach(group.items) { item in
                                    gearRow(item)
                                }
                            } label: {
                                HStack(spacing: 7) {
                                    BrandAvatarView(brand: group.brand, size: 18, maxWidth: 26, category: selectedCategory)
                                    Text("\(L10n.brandDisplay(group.brand)) (\(group.items.count))")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(10)
                }
            }

            Divider()

            HStack {
                Text(L10n.t("共 \(filteredItems.count) 件器材", "\(filteredItems.count) items"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 440, height: 470)
        .onAppear {
            selectedCategory = initialCategory
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
    }

    private func categoryChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(active ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme)))
                .foregroundStyle(active ? ShaveTheme.accent : .primary)
        }
        .buttonStyle(.plain)
    }

    private func gearRow(_ item: GearItem) -> some View {
        let isPicked = item.id == selectedGearID
        let isHovered = hoveredID == item.id
        let specs = GearSpecFormatter.specTags(for: item).prefix(3)

        return Button {
            onSelect(item)
        } label: {
            HStack(spacing: 8) {
                if selectedCategory == nil {
                    TagPill(text: item.category.singularName, neutral: true)
                        .fixedSize()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.model.isEmpty ? item.name : item.model)
                        .font(.system(size: 13, weight: isPicked ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !specs.isEmpty {
                        Text(specs.joined(separator: " · "))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !item.status.isDefaultNormal {
                    TagPill(text: item.status.displayName, color: ShaveTheme.statusColor(for: item.status))
                        .fixedSize()
                }

                if isPicked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(ShaveTheme.accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isPicked ? ShaveTheme.accentSoft : (isHovered ? ShaveTheme.subtleSurface(scheme) : Color.clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hoveredID = item.id } else if hoveredID == item.id { hoveredID = nil }
        }
    }
}
