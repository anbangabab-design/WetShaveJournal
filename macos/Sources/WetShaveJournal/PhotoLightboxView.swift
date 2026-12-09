import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 通用 Lightbox 数据模型

struct LightboxPhotoItem: Identifiable, Hashable {
    enum Source: Hashable {
        case stored(hash: String)
        case staged(hash: String, jpegData: Data)
    }

    let id: String
    let source: Source
    var isCover: Bool

    var hash: String { id }
}

struct PhotoLightboxPresentation: Identifiable, Equatable {
    let id = UUID()
    let items: [LightboxPhotoItem]
    let initialIndex: Int
    let title: String?

    init(items: [LightboxPhotoItem], initialIndex: Int = 0, title: String? = nil) {
        self.items = items
        self.initialIndex = items.isEmpty ? 0 : min(max(0, initialIndex), items.count - 1)
        self.title = title
    }
}

// MARK: - Window-scoped AppKit key handling for native SwiftUI sheets

/// The representable's view discovers the actual sheet window after mounting.
/// App-wide local monitors must pass through events for every other window.
@MainActor
struct PhotoKeyEventScope: NSViewRepresentable {
    let handle: (NSEvent) -> NSEvent?

    func makeNSView(context: Context) -> ScopeView { ScopeView() }

    func updateNSView(_ view: ScopeView, context: Context) {
        view.handle = handle
    }

    static func dismantleNSView(_ view: ScopeView, coordinator: ()) {
        view.stopMonitoring()
        view.handle = nil
    }

    final class ScopeView: NSView {
        var handle: ((NSEvent) -> NSEvent?)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window,
                      event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                      let handle = self.handle else { return event }
                return handle(event)
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

enum PhotoZoomGeometry {
    /// SwiftUI lays out in points; 1:1 maps each stored pixel to a backing pixel.
    static func actualScale(pixelWidth: Int, fittedWidth: CGFloat, displayScale: CGFloat) -> CGFloat {
        guard pixelWidth > 0, fittedWidth.isFinite, fittedWidth > 0,
              displayScale.isFinite, displayScale > 0 else { return 1 }
        return CGFloat(pixelWidth) / (fittedWidth * displayScale)
    }
}

// MARK: - 原生 macOS 全屏 Lightbox 灯箱视图

struct PhotoLightboxView: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale

    let presentation: PhotoLightboxPresentation

    @State private var currentIndex: Int
    @State private var loadedImage: CGImage? = nil
    @State private var loadFailed: Bool = false
    @State private var isLoading: Bool = false

    // 缩放与平移状态（zoomScale == 1.0 表示「适合窗口」尺寸）
    @State private var zoomScale: CGFloat = 1.0
    @State private var viewingActualPixels = false
    @State private var magnifyBaseScale: CGFloat? = nil
    @State private var panOffset: CGSize = .zero
    @State private var dragTranslation: CGSize = .zero
    @State private var viewportSize: CGSize = .zero

    init(presentation: PhotoLightboxPresentation) {
        self.presentation = presentation
        _currentIndex = State(initialValue: presentation.initialIndex)
    }

    private var currentItem: LightboxPhotoItem? {
        guard presentation.items.indices.contains(currentIndex) else { return nil }
        return presentation.items[currentIndex]
    }

    private var canGoPrevious: Bool { currentIndex > 0 }
    private var canGoNext: Bool { currentIndex + 1 < presentation.items.count }

    private func fitSize(for image: CGImage, in viewport: CGSize) -> CGSize {
        let vw = max(1, viewport.width)
        let vh = max(1, viewport.height)
        let pw = CGFloat(max(1, image.width))
        let ph = CGFloat(max(1, image.height))
        let imgAspect = pw / ph
        let viewAspect = vw / vh
        if imgAspect > viewAspect {
            return CGSize(width: vw, height: vw / imgAspect)
        } else {
            return CGSize(width: vh * imgAspect, height: vh)
        }
    }

    private func actualSizeScale(for image: CGImage, in viewport: CGSize) -> CGFloat {
        let fit = fitSize(for: image, in: viewport)
        return PhotoZoomGeometry.actualScale(pixelWidth: image.width, fittedWidth: fit.width, displayScale: displayScale)
    }

    private func zoomBounds(for image: CGImage?, in viewport: CGSize) -> (min: CGFloat, max: CGFloat, oneToOne: CGFloat) {
        guard let image, viewport.width > 1, viewport.height > 1 else {
            return (0.5, 6.0, 1.0)
        }
        let oneToOne = actualSizeScale(for: image, in: viewport)
        let minScale = min(0.5, oneToOne)
        let maxScale = max(6.0, oneToOne * 3.0)
        return (minScale, maxScale, oneToOne)
    }

    private func clampedOffset(_ raw: CGSize, image: CGImage?, zoom: CGFloat, viewport: CGSize) -> CGSize {
        guard let image, viewport.width > 1, viewport.height > 1 else { return .zero }
        let fit = fitSize(for: image, in: viewport)
        let renderedW = fit.width * zoom
        let renderedH = fit.height * zoom
        let maxX = max(0, (renderedW - viewport.width) / 2)
        let maxY = max(0, (renderedH - viewport.height) / 2)
        return CGSize(
            width: min(maxX, max(-maxX, raw.width)),
            height: min(maxY, max(-maxY, raw.height))
        )
    }

    private var isAtFit: Bool {
        !viewingActualPixels && abs(zoomScale - 1.0) < 0.02
    }

    private var isAtOneToOne: Bool {
        guard let img = loadedImage, viewportSize.width > 1 else { return false }
        let oneToOne = actualSizeScale(for: img, in: viewportSize)
        return viewingActualPixels || abs(zoomScale / oneToOne - 1) < 0.005
    }

    private var canPan: Bool {
        guard let img = loadedImage, viewportSize.width > 1, viewportSize.height > 1 else { return false }
        let fit = fitSize(for: img, in: viewportSize)
        return (fit.width * zoomScale > viewportSize.width + 1) || (fit.height * zoomScale > viewportSize.height + 1)
    }

    private var zoomBadgeText: String {
        guard let img = loadedImage, viewportSize.width > 1 else {
            return L10n.t("适合", "Fit")
        }
        let oneToOne = actualSizeScale(for: img, in: viewportSize)
        let actualPercent = Int((zoomScale / oneToOne * 100).rounded())
        if isAtFit {
            return "\(L10n.t("适合", "Fit")) · \(actualPercent)%"
        }
        if isAtOneToOne {
            return "1:1 · 100%"
        }
        return "\(actualPercent)%"
    }

    var body: some View {
        let _ = store.language
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let idealW = min(1240, max(760, screenFrame.width - 96))
        let idealH = min(860, max(560, screenFrame.height - 96))

        VStack(spacing: 0) {
            topToolbar
            Divider().overlay(Color.white.opacity(0.08))
            photoCanvas
            Divider().overlay(Color.white.opacity(0.08))
            bottomBar
        }
        .background(Color(red: 0.06, green: 0.065, blue: 0.075))
        .preferredColorScheme(.dark)
        .frame(minWidth: 680, idealWidth: idealW, maxWidth: .infinity,
               minHeight: 500, idealHeight: idealH, maxHeight: .infinity)
        .background {
            PhotoKeyEventScope(handle: handleKeyEvent)
                .accessibilityHidden(true)
        }
        .onChange(of: displayScale) { _, _ in updateZoomForViewport(viewportSize) }
        .task(id: "\(currentItem?.id ?? "")|\(store.photoReloadToken)") {
            await loadCurrentPhoto()
        }
    }

    // MARK: - 顶部控制栏

    private var topToolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let title = presentation.title, !title.isEmpty {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                if let img = loadedImage {
                    Text("\(img.width) × \(img.height)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                lightboxControlButton(
                    systemImage: "minus.magnifyingglass",
                    help: L10n.t("缩小 (⌘-)", "Zoom Out (⌘-)")
                ) {
                    zoomOut()
                }
                .disabled(loadedImage == nil)

                Text(zoomBadgeText)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .frame(minWidth: 82)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.08)))

                lightboxControlButton(
                    systemImage: "plus.magnifyingglass",
                    help: L10n.t("放大 (⌘+)", "Zoom In (⌘+)")
                ) {
                    zoomIn()
                }
                .disabled(loadedImage == nil)

                Button {
                    toggleFitAndActualSize()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isAtFit ? "1.magnifyingglass" : "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 12, weight: .semibold))
                        Text(isAtFit ? L10n.t("原像素 1:1", "Actual 1:1") : L10n.t("适合窗口", "Fit Window"))
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(loadedImage == nil)
                .help(L10n.t("在适合窗口与馆藏照片 1:1 像素之间切换（⌘1 / 双击）", "Toggle Fit Window / Stored Photo Pixels 1:1 (⌘1 / Double-click)"))
            }

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.14)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("关闭 (ESC)", "Close (ESC)"))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(Color.black.opacity(0.32))
    }

    private func lightboxControlButton(systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.10)))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: - 主照片画布

    private var photoCanvas: some View {
        GeometryReader { geo in
            let currentOffset = clampedOffset(
                CGSize(
                    width: panOffset.width + dragTranslation.width,
                    height: panOffset.height + dragTranslation.height
                ),
                image: loadedImage,
                zoom: zoomScale,
                viewport: geo.size
            )

            ZStack {
                Color.clear
                    .contentShape(Rectangle())

                if let cgImage = loadedImage {
                    let fit = fitSize(for: cgImage, in: geo.size)
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fit.width * zoomScale, height: fit.height * zoomScale)
                        .offset(currentOffset)
                        .onTapGesture(count: 2) {
                            toggleFitAndActualSize()
                        }
                        .gesture(
                            DragGesture(minimumDistance: 2)
                                .onChanged { value in
                                    guard canPan else { return }
                                    dragTranslation = value.translation
                                }
                                .onEnded { value in
                                    guard canPan else {
                                        dragTranslation = .zero
                                        return
                                    }
                                    panOffset = clampedOffset(
                                        CGSize(
                                            width: panOffset.width + value.translation.width,
                                            height: panOffset.height + value.translation.height
                                        ),
                                        image: loadedImage,
                                        zoom: zoomScale,
                                        viewport: geo.size
                                    )
                                    dragTranslation = .zero
                                }
                        )
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    let base = magnifyBaseScale ?? zoomScale
                                    magnifyBaseScale = base
                                    let bounds = zoomBounds(for: loadedImage, in: geo.size)
                                    let next = min(bounds.max, max(bounds.min, base * value.magnification))
                                    viewingActualPixels = false
                                    zoomScale = next
                                    panOffset = clampedOffset(panOffset, image: loadedImage, zoom: next, viewport: geo.size)
                                }
                                .onEnded { _ in
                                    magnifyBaseScale = nil
                                    panOffset = clampedOffset(panOffset, image: loadedImage, zoom: zoomScale, viewport: geo.size)
                                }
                        )
                } else if loadFailed {
                    VStack(spacing: 12) {
                        Image(systemName: "icloud.and.arrow.down")
                            .font(.system(size: 36))
                            .foregroundStyle(ShaveTheme.amber)
                        Text(L10n.t("照片待同步或本机文件缺失", "Photo Pending Sync"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(L10n.t("请确认云盘已挂载并点击重试同步", "Make sure cloud storage is mounted and retry sync."))
                            .font(.system(size: 13))
                            .foregroundStyle(Color.white.opacity(0.65))
                        Button {
                            Task { await store.retryPhotoSync() }
                        } label: {
                            HStack(spacing: 6) {
                                if store.isCloudSyncing {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                                Text(store.isCloudSyncing ? L10n.t("同步中...", "Syncing...") : L10n.t("重试同步", "Retry Sync"))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ShaveTheme.accent)
                        .disabled(store.isCloudSyncing)
                    }
                    .padding(24)
                } else if isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }

                // 多图左右切图浮钮
                if presentation.items.count > 1 {
                    HStack {
                        navArrowButton(systemImage: "chevron.left", enabled: canGoPrevious) {
                            goToPrevious()
                        }
                        Spacer()
                        navArrowButton(systemImage: "chevron.right", enabled: canGoNext) {
                            goToNext()
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .onAppear {
                viewportSize = geo.size
            }
            .onChange(of: geo.size) { _, newSize in
                viewportSize = newSize
                updateZoomForViewport(newSize)
            }
        }
        .padding(.vertical, 6)
    }

    private func navArrowButton(systemImage: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(enabled ? 0.95 : 0.28))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.black.opacity(enabled ? 0.50 : 0.20)))
                .overlay(Circle().stroke(Color.white.opacity(enabled ? 0.22 : 0.08), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - 底部页码、主图标识与缩略图跳转条

    private var bottomBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                Text("\(min(currentIndex + 1, max(1, presentation.items.count))) / \(presentation.items.count)")
                    .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.10)))

                if currentItem?.isCover == true {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10.5))
                        Text(L10n.t("主图", "Cover"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(ShaveTheme.accent))
                }
            }

            if presentation.items.count > 1 {
                Spacer(minLength: 8)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(presentation.items.enumerated()), id: \.element.id) { idx, item in
                            Button {
                                selectPhoto(at: idx)
                            } label: {
                                LightboxMiniThumb(item: item, isSelected: idx == currentIndex)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: 420)
                Spacer(minLength: 8)
            } else {
                Spacer()
            }

            Text(L10n.t("←/→ 切图 · ⌘+/⌘- 缩放 · 双击 1:1 · ESC 关闭", "←/→ Navigate · ⌘+/⌘- Zoom · Double-click 1:1 · ESC Close"))
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.45))
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.32))
    }

    // MARK: - 交互逻辑与键盘监听

    private func selectPhoto(at index: Int) {
        guard presentation.items.indices.contains(index), index != currentIndex else { return }
        currentIndex = index
        // Invalidate the old canvas immediately, before the next load task starts.
        loadedImage = nil
        loadFailed = false
        isLoading = true
        resetZoomAndPan(animated: false)
    }

    private func goToPrevious() {
        guard canGoPrevious else { return }
        selectPhoto(at: currentIndex - 1)
    }

    private func goToNext() {
        guard canGoNext else { return }
        selectPhoto(at: currentIndex + 1)
    }

    private func resetZoomAndPan(animated: Bool) {
        let apply = {
            viewingActualPixels = false
            zoomScale = 1.0
            panOffset = .zero
            dragTranslation = .zero
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.16), apply)
        } else {
            apply()
        }
    }

    private func setZoom(_ target: CGFloat, animated: Bool = true) {
        let bounds = zoomBounds(for: loadedImage, in: viewportSize)
        let clamped = min(bounds.max, max(bounds.min, target))
        let nextOffset = clampedOffset(panOffset, image: loadedImage, zoom: clamped, viewport: viewportSize)
        let apply = {
            viewingActualPixels = false
            zoomScale = clamped
            panOffset = nextOffset
            dragTranslation = .zero
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.14), apply)
        } else {
            apply()
        }
    }

    private func zoomIn() {
        guard loadedImage != nil else { return }
        setZoom(zoomScale * 1.25)
    }

    private func zoomOut() {
        guard loadedImage != nil else { return }
        setZoom(zoomScale / 1.25)
    }

    private func toggleFitAndActualSize() {
        guard let img = loadedImage, viewportSize.width > 1, viewportSize.height > 1 else { return }
        if isAtFit {
            let target = actualSizeScale(for: img, in: viewportSize)
            withAnimation(.easeInOut(duration: 0.18)) {
                viewingActualPixels = true
                zoomScale = target
                panOffset = .zero
                dragTranslation = .zero
            }
        } else {
            resetZoomAndPan(animated: true)
        }
    }

    private func updateZoomForViewport(_ viewport: CGSize) {
        guard let img = loadedImage, viewport.width > 1, viewport.height > 1 else { return }
        if viewingActualPixels {
            zoomScale = actualSizeScale(for: img, in: viewport)
        }
        panOffset = clampedOffset(panOffset, image: img, zoom: zoomScale, viewport: viewport)
    }

    private func loadCurrentPhoto() async {
        guard let item = currentItem else {
            loadedImage = nil
            loadFailed = true
            isLoading = false
            return
        }
        isLoading = true
        loadFailed = false
        loadedImage = nil
        resetZoomAndPan(animated: false)

        let storage = store.photoStorage
        let reloadToken = store.photoReloadToken
        do {
            let cgImage: CGImage
            switch item.source {
            case .stored(let hash):
                cgImage = try await storage.fullImage(hash: hash)
            case .staged(_, let data):
                let decoded = await Task.detached(priority: .userInitiated) {
                    PhotoStorageService.decodeImage(from: data, maxPixels: 2048)
                }.value
                guard let decoded else { throw CocoaError(.fileReadCorruptFile) }
                cgImage = decoded
            }
            guard !Task.isCancelled, currentItem?.id == item.id, reloadToken == store.photoReloadToken else { return }
            loadedImage = cgImage
            loadFailed = false
            isLoading = false
        } catch {
            guard !Task.isCancelled, currentItem?.id == item.id, reloadToken == store.photoReloadToken else { return }
            loadedImage = nil
            loadFailed = true
            isLoading = false
        }
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let noAltCtrl = !flags.contains(.option) && !flags.contains(.control)

        if event.keyCode == 53 { // ESC
            dismiss()
            return nil
        }
        if event.keyCode == 123 && noAltCtrl && !flags.contains(.command) { // Left Arrow
            goToPrevious()
            return nil
        }
        if event.keyCode == 124 && noAltCtrl && !flags.contains(.command) { // Right Arrow
            goToNext()
            return nil
        }
        if flags.contains(.command) && noAltCtrl {
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if chars == "+" || chars == "=" || event.keyCode == 24 || event.keyCode == 69 {
                zoomIn()
                return nil
            }
            if chars == "-" || chars == "_" || event.keyCode == 27 || event.keyCode == 78 {
                zoomOut()
                return nil
            }
            if chars == "0" || event.keyCode == 29 || event.keyCode == 82 {
                resetZoomAndPan(animated: true)
                return nil
            }
            if chars == "1" || event.keyCode == 18 || event.keyCode == 83 {
                toggleFitAndActualSize()
                return nil
            }
        }
        return event
    }
}

private struct LightboxMiniThumb: View {
    @EnvironmentObject var store: JournalStore
    let item: LightboxPhotoItem
    let isSelected: Bool

    @State private var thumb: CGImage? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.white.opacity(0.08))
            if let cg = thumb {
                Image(decorative: cg, scale: 1.0)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(isSelected ? ShaveTheme.accent : Color.white.opacity(0.16), lineWidth: isSelected ? 2 : 1)
        )
        .opacity(isSelected ? 1 : 0.72)
        .task(id: "\(item.id)|\(store.photoReloadToken)") {
            switch item.source {
            case .stored(let hash):
                if let hit = store.photoStorage.cachedThumbnail(hash: hash, pixels: 96) {
                    thumb = hit
                } else {
                    thumb = try? await store.photoStorage.thumbnail(hash: hash, pixels: 96)
                }
            case .staged(_, let data):
                thumb = await Task.detached(priority: .utility) {
                    PhotoStorageService.decodeImage(from: data, maxPixels: 96)
                }.value
            }
        }
    }
}

// MARK: - 通用异步缩略图加载器与待同步占位卡

enum AsyncPhotoState {
    case loading
    case ready(CGImage)
    case pendingSync
}

struct StoredPhotoThumbnailLoader<Content: View>: View {
    @EnvironmentObject var store: JournalStore

    let hash: String
    var stagedThumbnail: CGImage? = nil
    var pixels: Int = 240
    @ViewBuilder let content: (AsyncPhotoState) -> Content

    @State private var loadedHash: String = ""
    @State private var state: AsyncPhotoState = .loading

    private var resolvedState: AsyncPhotoState {
        if let stagedThumbnail {
            return .ready(stagedThumbnail)
        }
        if let memHit = store.photoStorage.cachedThumbnail(hash: hash, pixels: pixels) {
            return .ready(memHit)
        }
        if loadedHash == hash {
            return state
        }
        return .loading
    }

    var body: some View {
        content(resolvedState)
            .task(id: "\(hash)|\(pixels)|\(stagedThumbnail != nil)|\(store.photoReloadToken)") {
                if let stagedThumbnail {
                    loadedHash = hash
                    state = .ready(stagedThumbnail)
                    return
                }
                if let memHit = store.photoStorage.cachedThumbnail(hash: hash, pixels: pixels) {
                    loadedHash = hash
                    state = .ready(memHit)
                    return
                }
                loadedHash = hash
                state = .loading
                do {
                    let img = try await store.photoStorage.thumbnail(hash: hash, pixels: pixels)
                    guard !Task.isCancelled else { return }
                    loadedHash = hash
                    state = .ready(img)
                } catch {
                    guard !Task.isCancelled else { return }
                    loadedHash = hash
                    state = .pendingSync
                }
            }
    }
}

struct PendingSyncPhotoTile: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    var width: CGFloat = 128
    var height: CGFloat = 104

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(ShaveTheme.amber)

            Text(L10n.t("照片待同步", "Pending Sync"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Button {
                Task { await store.retryPhotoSync() }
            } label: {
                HStack(spacing: 4) {
                    if store.isCloudSyncing {
                        ProgressView().controlSize(.mini)
                    }
                    Text(store.isCloudSyncing ? L10n.t("同步中", "Syncing") : L10n.t("重试同步", "Retry Sync"))
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(store.isCloudSyncing)
        }
        .padding(8)
        .frame(width: width, height: height)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ShaveTheme.subtleSurface(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    ShaveTheme.amber.opacity(0.45),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
        )
    }
}

// MARK: - 多选文件 / 拖拽 / ⌘V 粘贴照片导入辅助

enum PhotoImportPayload: Sendable {
    case fileURL(URL)
    case imageData(Data)
}

struct PreparedStagedPhoto: Sendable {
    let hash: String
    let jpegData: Data
    let thumbnail: CGImage?
}

enum PhotoInputHelper {
    static let allowedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "gif", "bmp"
    ]
    static let allowedImageTypes: [UTType] = [.png, .jpeg, .heic, .webP, .tiff, .gif, .bmp]

    @MainActor
    static func pickMultiplePhotoURLs(title: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = allowedImageTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.title = title
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }

    static func clipboardImageFileURLs() -> [URL] {
        let pb = NSPasteboard.general
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return []
        }
        return urls.filter { allowedImageExtensions.contains($0.pathExtension.lowercased()) }
    }

    static func hasClipboardImageWithoutPlainText() -> Bool {
        let pb = NSPasteboard.general
        let imageURLs = clipboardImageFileURLs()
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty,
           imageURLs.isEmpty,
           pb.data(forType: .png) == nil,
           pb.data(forType: .tiff) == nil {
            return false
        }
        if !imageURLs.isEmpty {
            return true
        }
        return pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil
    }

    static func clipboardPhotoPayloads() -> [PhotoImportPayload] {
        let pb = NSPasteboard.general
        let fileURLs = clipboardImageFileURLs()
        if !fileURLs.isEmpty {
            return fileURLs.map { .fileURL($0) }
        }
        if let pngData = pb.data(forType: .png), !pngData.isEmpty {
            return [.imageData(pngData)]
        }
        if let tiffData = pb.data(forType: .tiff), !tiffData.isEmpty {
            return [.imageData(tiffData)]
        }
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage] {
            let payloads: [PhotoImportPayload] = images.compactMap { img in
                guard let tiff = img.tiffRepresentation, !tiff.isEmpty else { return nil }
                return .imageData(tiff)
            }
            if !payloads.isEmpty { return payloads }
        }
        return []
    }

    static func extractDroppedPayloads(
        from providers: [NSItemProvider],
        completion: @escaping @Sendable ([PhotoImportPayload]) -> Void
    ) -> Bool {
        let lock = NSLock()
        var collected: [(index: Int, payload: PhotoImportPayload)] = []
        let group = DispatchGroup()
        var acceptedAny = false

        for (idx, provider) in providers.enumerated() {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                acceptedAny = true
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    defer { group.leave() }
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else {
                        resolvedURL = nil
                    }
                    guard let fileURL = resolvedURL,
                          allowedImageExtensions.contains(fileURL.pathExtension.lowercased()) else {
                        return
                    }
                    lock.lock()
                    collected.append((idx, .fileURL(fileURL)))
                    lock.unlock()
                }
            } else if let imageType = provider.registeredTypeIdentifiers.first(where: {
                UTType($0)?.conforms(to: .image) == true
            }) {
                acceptedAny = true
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: imageType) { data, _ in
                    defer { group.leave() }
                    guard let data, !data.isEmpty else { return }
                    lock.lock()
                    collected.append((idx, .imageData(data)))
                    lock.unlock()
                }
            }
        }

        if acceptedAny {
            group.notify(queue: .global(qos: .userInitiated)) {
                let ordered = collected.sorted { $0.index < $1.index }.map(\.payload)
                completion(ordered)
            }
        }
        return acceptedAny
    }

    static func preparePayloads(
        _ payloads: [PhotoImportPayload],
        using storage: PhotoStorageService,
        thumbPixels: Int?
    ) async -> (photos: [PreparedStagedPhoto], failedCount: Int) {
        await Task.detached(priority: .userInitiated) {
            var prepared: [PreparedStagedPhoto] = []
            var failed = 0
            for payload in payloads {
                do {
                    let result: (hash: String, data: Data)
                    switch payload {
                    case .fileURL(let url):
                        result = try storage.preparePhoto(from: url)
                    case .imageData(let data):
                        result = try storage.preparePhoto(data: data)
                    }
                    let thumb = thumbPixels.flatMap { PhotoStorageService.decodeImage(from: result.data, maxPixels: $0) }
                    prepared.append(PreparedStagedPhoto(hash: result.hash, jpegData: result.data, thumbnail: thumb))
                } catch {
                    failed += 1
                }
            }
            return (prepared, failed)
        }.value
    }
}
