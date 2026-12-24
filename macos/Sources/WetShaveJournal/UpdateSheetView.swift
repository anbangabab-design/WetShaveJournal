import SwiftUI
import AppKit

/// FlClash 风格原生更新弹窗 Sheet（R06：独立视图文件，展示版本对比、双语更新日志、下载进度与 SHA-256 一致性校验状态）
struct UpdateSheetView: View {
    @EnvironmentObject var updateService: UpdateService
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme
    @State private var confirmDiscardKey = false

    let release: GitHubReleaseInfo

    private var appIconImage: NSImage {
        if let icnsPath = Bundle.main.path(forResource: "AppIcon", ofType: "icns"),
           let img = NSImage(contentsOfFile: icnsPath) {
            return img
        }
        return NSApp.applicationIconImage
    }

    var body: some View {
        let _ = store.language
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Image(nsImage: appIconImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("发现新版本 v\(release.version)", "Update Available: v\(release.version)"))
                        .font(.system(size: 18, weight: .bold))

                    HStack(spacing: 6) {
                        TagPill(text: L10n.t("当前 v\(AppMetadata.version)", "Current v\(AppMetadata.version)"), neutral: true)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        TagPill(text: "v\(release.version)", color: ShaveTheme.accent)

                        if let asset = release.matchedAsset {
                            Text(asset.size > 0
                                 ? "· \(asset.name) (\(UpdateService.formatMB(asset.size)))"
                                 : "· \(asset.name)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)

            Divider()

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L10n.t("更新日志", "Release Notes"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if release.hasTrustedDigest {
                        TagPill(text: L10n.t("支持 SHA-256 校验", "SHA-256 Verified"), color: ShaveTheme.forest)
                    } else if release.isFromWebFallback {
                        TagPill(text: L10n.t("网页通道（需手动核验）", "Web Fallback (Manual Verify)"), color: ShaveTheme.amber)
                    }
                }

                let displayedNotes = UpdateService.localizedReleaseNotes(from: release.body, isEnglish: L10n.isEnglish)
                ScrollView {
                    Text(
                        displayedNotes.isEmpty
                            ? L10n.t("点击下方「前往发布页」查看完整更新说明。", "Click \"Release Page\" below to view full release notes.")
                            : displayedNotes
                    )
                    .font(.system(size: 14.5))
                    .lineSpacing(4.5)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
                }
                .frame(maxWidth: .infinity, minHeight: 170, maxHeight: 240)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(ShaveTheme.subtleSurface(scheme)))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1))

                if store.hasUnsavedAIKey {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.t("更新前请先处理尚未保存的 API Key。", "Your API key is unsaved. Save or discard this edit before updating."))
                        if let warning = store.keychainWarningMessage {
                            Text(warning).foregroundStyle(ShaveTheme.amber)
                        }
                        HStack {
                            Button(L10n.t("保存到钥匙串", "Save to Keychain")) { store.saveAIKeyForEndpoint() }
                            Button(L10n.t("放弃本次输入…", "Discard Edit…")) { confirmDiscardKey = true }
                                .confirmationDialog(L10n.t("放弃本次输入？已保存的密钥会保留。", "Discard this edit? Saved keys will be kept."),
                                                    isPresented: $confirmDiscardKey, titleVisibility: .visible) {
                                    Button(L10n.t("放弃输入", "Discard Edit"), role: .destructive) {
                                        store.discardUnsavedAIKey()
                                    }
                                    Button(L10n.t("取消", "Cancel"), role: .cancel) {}
                                }
                        }
                    }
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                switch updateService.downloadState {
                case .idle:
                    if release.hasDirectAsset && !release.hasTrustedDigest {
                        HStack(spacing: 8) {
                            Image(systemName: "shield.lefthalf.filled")
                                .foregroundStyle(ShaveTheme.amber)
                            Text(L10n.t(
                                "当前通过网页通道获取版本且暂未获取到 SHA-256 摘要，点击下载将先尝试通过 GitHub API 或同 Release 的 SHA256SUMS.txt 恢复摘要；若仍无法校验将不会自动打开安装包。",
                                "Fetched via web fallback without a SHA-256 digest yet. Downloading will first attempt to retrieve the digest via GitHub API or the Release's SHA256SUMS.txt; unverified installers will not auto-open."
                            ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.amber.opacity(0.08)))
                    }

                case .downloading(let progress, let downloaded, let total):
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(L10n.t("正在下载更新包...", "Downloading update..."))
                                .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                            if total > 0 {
                                Text("\(Int(progress * 100))% · \(UpdateService.formatMB(downloaded)) / \(UpdateService.formatMB(total))")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(UpdateService.formatMB(downloaded))
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if total > 0 {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .tint(ShaveTheme.accent)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(ShaveTheme.accent)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.accentSoft))

                case .preparing, .verifying, .stagingInstaller, .installingAndRelaunching, .waitingForBackgroundWork, .openingInstaller:
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Group {
                            switch updateService.downloadState {
                            case .preparing:
                                Text(L10n.t("正在准备安全下载…", "Preparing download…"))
                            case .stagingInstaller:
                                Text(L10n.t("正在验证发布者签名并静默解包…", "Verifying publisher signature & staging update…"))
                            case .installingAndRelaunching:
                                Text(L10n.t("正在安全替换应用并自动重启…", "Swapping app bundle and relaunching…"))
                            case .openingInstaller:
                                Text(L10n.t("正在打开安装窗口…", "Opening the installer window…"))
                            case .waitingForBackgroundWork(_, _, let installerOpened):
                                if store.hasUnsavedAIKey {
                                    Text(L10n.t("正在等待处理 API Key…", "Waiting for your API key choice…"))
                                } else {
                                    Text(installerOpened
                                     ? L10n.t("后台同步结束后，App 会自动退出。", "The app will quit when background work finishes.")
                                     : L10n.t("后台同步结束后，App 会自动完成更新并重启。", "The app will install and relaunch when background work finishes."))
                                }
                            default:
                                Text(L10n.t("正在校验安装包大小与 SHA-256 摘要…", "Verifying installer size and SHA-256 checksum…"))
                            }
                        }
                        .font(.system(size: 13.5, weight: .medium))
                        Spacer()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.accentSoft))

                case .completed(let fileURL, let sha256Hex, let installerOpened):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(ShaveTheme.forest)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("安装包已通过 SHA-256 校验", "Installer SHA-256 verified"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .help("SHA-256 \(sha256Hex)")
                                Text(installationMessage(installerOpened: installerOpened))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(L10n.t("在访达中显示", "Reveal")) {
                                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 13))
                        }
                        if let fallbackNotice = updateService.inPlaceFallbackNotice, !fallbackNotice.isEmpty {
                            Text(fallbackNotice)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.forest.opacity(0.10)))

                case .failed(let message):
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(ShaveTheme.crimson)
                        Text(message)
                            .font(.system(size: 12.5))
                            .foregroundStyle(ShaveTheme.crimson)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(ShaveTheme.crimson.opacity(0.08)))
                }
            }
            .padding(22)

            Divider()

            HStack(spacing: 10) {
                Button(L10n.t("忽略此版本", "Ignore This Version")) {
                    updateService.ignoreVersion(release.version)
                }
                .buttonStyle(.bordered)
                .disabled(updateService.downloadState.isBusy)

                Spacer()

                if updateService.downloadState.isBusy {
                    Button(L10n.t("取消", "Cancel")) {
                        updateService.cancelDownload()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)
                } else if case .completed(_, _, let installerOpened) = updateService.downloadState {
                    Button(L10n.t("稍后安装", "Install Later")) {
                        updateService.dismissSheet()
                    }
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.cancelAction)

                    Button(installerOpened
                           ? L10n.t("退出旧版以安装", "Quit to Install")
                           : L10n.t("重试打开并退出", "Retry & Quit")) {
                        Task {
                            await updateService.openInstallerAndQuitIfReady { [store] in store.canQuitForUpdate }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ShaveTheme.accent)
                    .disabled(!store.canQuitForUpdate)
                } else {
                    Button(L10n.t("前往发布页", "Release Page")) {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(.bordered)

                    if release.hasDirectAsset {
                        Button {
                            updateService.startDownload(for: release) { [store] in
                                store.canQuitForUpdate
                            }
                        } label: {
                            Label(
                                updateService.canPerformInPlaceUpdate
                                    ? L10n.t("下载并自动更新", "Download & Auto-Update")
                                    : L10n.t("下载并退出以安装", "Download & Quit to Install"),
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.hasUnsavedAIKey)
                        .tint(ShaveTheme.accent)
                        .keyboardShortcut(.defaultAction)
                    } else {
                        Button {
                            NSWorkspace.shared.open(release.htmlURL)
                            updateService.dismissSheet()
                        } label: {
                            Label(L10n.t("前往下载", "Open Release Page"), systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ShaveTheme.accent)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .frame(width: 530)
        .onChange(of: store.canQuitForUpdate) { _, canQuit in
            guard canQuit, case .waitingForBackgroundWork = updateService.downloadState else { return }
            Task {
                await updateService.openInstallerAndQuitIfReady { [store] in store.canQuitForUpdate }
            }
        }
    }

    private func installationMessage(installerOpened: Bool) -> String {
        if !installerOpened {
            return L10n.t("暂时无法打开安装包。可以重试，或在访达中查看。", "Could not open the installer. Retry or locate it in Finder.")
        }
        return L10n.t(
            "退出旧版后，把 App 图标拖到安装窗口里的 Applications 文件夹。",
            "After quitting the old version, drag the app icon onto Applications in the installer window."
        )
    }
}
