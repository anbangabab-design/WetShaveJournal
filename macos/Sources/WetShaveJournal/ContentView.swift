import SwiftUI
import AppKit

enum AppTab: String, CaseIterable, Identifiable {
    case journal = "湿剃日记"
    case gear = "器材库"
    case randomDraw = "随机抽签"
    case stats = "数据统计"
    case settings = "外观与设置"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .journal: return L10n.t("湿剃日记", "Journal")
        case .gear: return L10n.t("器材库", "Gear")
        case .randomDraw: return L10n.t("今日配装", "Today's Setup")
        case .stats: return L10n.t("数据统计", "Stats")
        case .settings: return L10n.t("设置", "Settings")
        }
    }

    var icon: String {
        switch self {
        case .journal: return "book.pages.fill"
        case .gear: return "tray.full.fill"
        case .randomDraw: return "dice.fill"
        case .stats: return "chart.xyaxis.line"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: JournalStore
    @EnvironmentObject var updateService: UpdateService
    @Environment(\.colorScheme) private var scheme

    @State private var selectedTab: AppTab = .journal
    @State private var journalEntryToReveal: String?
    @State private var setupSeedRequest: SetupSeedRequest? = nil
    @State private var journalFilters = JournalFilters()
    @State private var collapsedBrandsByCategory: [GearCategory: Set<String>] = [:]
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var lastObservedWindowWidth: CGFloat = 0
    @State private var showNewEntrySheet = false
    @State private var newEntryDraft: SOTDDraft? = nil

    var body: some View {
        let _ = store.language
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(AppTab.allCases.filter { $0 != .settings }, selection: $selectedTab) { tab in
                NavigationLink(value: tab) {
                    HStack(spacing: 10) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(ShaveTheme.accent)
                            .frame(width: 24)
                        Text(tab.displayName)
                            .font(.system(size: 15.5, weight: selectedTab == tab ? .semibold : .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                        if tab == .journal {
                            Text("\(store.database.entries.count)")
                                .font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        } else if tab == .gear && !store.database.pending.isEmpty {
                            Text("\(store.database.pending.count)")
                                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(ShaveTheme.amber.opacity(0.18)))
                                .foregroundStyle(ShaveTheme.amber)
                        }
                    }
                    .padding(.vertical, 5)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 182, ideal: 210, max: 252)
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Divider().padding(.horizontal, 10)
                    Button {
                        selectedTab = .settings
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: AppTab.settings.icon)
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            Text(AppTab.settings.displayName)
                            Spacer()
                        }
                        .font(.system(size: 15, weight: selectedTab == .settings ? .semibold : .regular))
                        .padding(10)
                        .background(selectedTab == .settings ? ShaveTheme.accentSoft : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedTab == .settings ? .isSelected : [])
                    .keyboardShortcut(",", modifiers: .command)
                    AppearanceSwitch(mode: $store.appearanceMode)
                        .padding(.horizontal, 4)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 13)
            }
        } detail: {
            ZStack(alignment: .bottom) {
                ShaveTheme.canvasBackground(scheme)
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    if store.isReadOnlyProtected {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(ShaveTheme.crimson)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("只读保护已启用：journal.json 读取失败", "Read-Only Protection Active: Failed to decode journal.json"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                if let err = store.loadErrorMessage {
                                    Text(err)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Button(L10n.t("打开数据目录", "Open Folder")) {
                                NSWorkspace.shared.open(store.dataDirectoryURL)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Button(L10n.t("重新加载", "Retry")) {
                                store.load()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ShaveTheme.accent)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(ShaveTheme.crimson.opacity(scheme == .dark ? 0.18 : 0.10))
                        Divider()
                    }

                    Group {
                        switch selectedTab {
                        case .journal:
                            JournalView(entryToReveal: $journalEntryToReveal, filters: $journalFilters, onCreateNew: {
                                newEntryDraft = nil
                                showNewEntrySheet = true
                            })
                        case .gear:
                            GearLibraryView(
                                collapsedBrandsByCategory: $collapsedBrandsByCategory,
                                onOpenJournalEntry: { entryID in
                                    journalEntryToReveal = entryID
                                    selectedTab = .journal
                                }
                            )
                        case .randomDraw:
                            RandomDrawView(
                                seedRequest: $setupSeedRequest,
                                onRecordSOTD: { draft in
                                    newEntryDraft = draft
                                    showNewEntrySheet = true
                                }
                            )
                        case .stats:
                            StatsView(onSeedSetup: { req in
                                setupSeedRequest = req
                                selectedTab = .randomDraw
                            })
                        case .settings:
                            SettingsView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // 底部 Toast（单一 ToastState，非加载态 2.5 秒自动淡出，点 × 无条件立即关闭）
                if let toast = store.toast {
                    HStack(spacing: 10) {
                        if toast.isLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: store.isReadOnlyProtected ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(store.isReadOnlyProtected ? ShaveTheme.crimson : ShaveTheme.forest)
                        }
                        Text(toast.message)
                            .font(.system(size: 14.5, weight: .medium))
                        Button {
                            store.dismissToast()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .id(toast.id)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.22), value: store.toast)
            .navigationTitle("")
            .toolbar {
                if selectedTab != .journal {
                    ToolbarItemGroup(placement: .primaryAction) {
                        SyncNotesButton()
                        Button {
                            newEntryDraft = nil
                            showNewEntrySheet = true
                        } label: {
                            Label(L10n.t("记一次 SOTD", "New SOTD"), systemImage: "plus")
                        }
                        .buttonStyle(.glassProminent)
                        .tint(ShaveTheme.accent)
                        .disabled(store.isReadOnlyProtected)
                    }
                }
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        let w = geo.size.width
                        lastObservedWindowWidth = w
                        if w > 0 && w < 860 {
                            columnVisibility = .detailOnly
                        }
                    }
                    .onChange(of: geo.size.width) { _, newWidth in
                        let prev = lastObservedWindowWidth
                        lastObservedWindowWidth = newWidth
                        guard newWidth > 0 else { return }
                        if prev >= 860 && newWidth < 860 && columnVisibility != .detailOnly {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                columnVisibility = .detailOnly
                            }
                        } else if prev > 0 && prev < 960 && newWidth >= 960 && columnVisibility == .detailOnly {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                columnVisibility = .automatic
                            }
                        }
                    }
            }
        )
        .task {
            if let notice = updateService.handleStartupConfirmationIfNeeded() {
                if notice.isError {
                    updateService.menuAlertMessage = notice.message
                } else {
                    store.showToast(notice.message, isLoading: false)
                }
            }
            await store.performStartupCloudSyncIfConfigured()
            await updateService.performSilentLaunchCheckIfEnabled()
        }
        .sheet(isPresented: $showNewEntrySheet) {
            EntryEditorSheet(editingEntry: nil, draft: newEntryDraft)
                .environmentObject(store)
        }
        .sheet(item: $updateService.availableRelease, onDismiss: {
            Task { @MainActor in
                updateService.updateSheetDidDismiss()
            }
        }) { release in
            UpdateSheetView(release: release)
                .environmentObject(updateService)
                .environmentObject(store)
        }
        .alert(
            L10n.t("检查更新", "Check for Updates"),
            isPresented: Binding(
                get: { updateService.menuAlertMessage != nil },
                set: { if !$0 { updateService.menuAlertMessage = nil } }
            )
        ) {
            Button(L10n.t("好", "OK"), role: .cancel) {
                updateService.menuAlertMessage = nil
            }
        } message: {
            Text(updateService.menuAlertMessage ?? "")
        }
    }
}

struct SyncNotesButton: View {
    @EnvironmentObject private var store: JournalStore

    var body: some View {
        let title = store.isSyncing ? L10n.t("同步中...", "Syncing...") : L10n.t("同步备忘录", "Sync Notes")
        Button {
            Task { await store.syncFromAppleNotes() }
        } label: {
            Label(title, systemImage: "arrow.triangle.2.circlepath")
        }
        .help(title)
        .disabled(store.isSyncing || store.isReadOnlyProtected)
    }
}

private struct AppearanceSwitch: View {
    @Binding var mode: AppearanceMode
    @GestureState private var dragX: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let modes = AppearanceMode.allCases
        GeometryReader { geometry in
            let width = max(1, geometry.size.width / CGFloat(modes.count))
            let position = CGFloat(modes.firstIndex(of: mode) ?? 0) * width
            let offset = dragX.map { min(max(0, $0 - width / 2), width * CGFloat(modes.count - 1)) } ?? position
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.045))
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .frame(width: width, height: 32)
                    .scaleEffect(x: dragX == nil || reduceMotion ? 1 : 1.08, y: dragX == nil || reduceMotion ? 1 : 0.95)
                    .offset(x: offset)
                    .animation(reduceMotion || dragX != nil ? nil : .spring(duration: 0.35, bounce: 0.27), value: offset)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: dragX != nil)
                HStack(spacing: 0) {
                    ForEach(modes) { option in
                        Button {
                            mode = option
                        } label: {
                            Image(systemName: option.icon)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(mode == option ? ShaveTheme.accent : .secondary)
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.displayName)
                        .accessibilityAddTraits(mode == option ? .isSelected : [])
                        .help(option.displayName)
                    }
                }
                .highPriorityGesture(DragGesture(minimumDistance: 4)
                    .updating($dragX) { value, state, _ in state = value.location.x }
                    .onEnded { value in
                        mode = modes[AppearanceMode.segmentIndex(at: value.location.x, width: geometry.size.width)]
                    })
            }
        }
        .frame(height: 32)
        .padding(4)
        .glassEffect(.regular, in: Capsule())
    }
}
