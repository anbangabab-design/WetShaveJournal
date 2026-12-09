import SwiftUI
import AppKit

struct JournalBackupControls: View {
    @EnvironmentObject var store: JournalStore
    @State private var busy = false
    @State private var status = ""
    @State private var isFailure = false
    @State private var resultURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            FlowLayout(spacing: 10, lineSpacing: 8) {
                Button { quickBackup() } label: {
                    Label(L10n.t("快速备份（仅 JSON）", "Quick Backup (JSON Only)"), systemImage: "doc.on.doc")
                }.disabled(busy || store.isReadOnlyProtected)
                Button { exportBackup() } label: {
                    Label(L10n.t("导出完整备份…", "Export Full Backup…"), systemImage: "externaldrive.badge.plus")
                }.disabled(busy || store.isReadOnlyProtected)
                Button { restoreBackup() } label: {
                    Label(L10n.t("从备份恢复到新目录…", "Restore to a New Folder…"), systemImage: "arrow.counterclockwise")
                }.disabled(busy)
            }
            .buttonStyle(.bordered)
            Text(L10n.t("快速备份不含照片。完整备份含日记、器材、库中保存的 JPEG 副本（含已解除关联的照片）和自定义品牌图标；不含相机原片、API 密钥或同步设置。",
                        "Quick backups contain no photos. Full backups contain the journal, gear, stored JPEG copies (including detached ones) and custom logos, not camera originals, API keys or sync settings."))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if busy {
                HStack { ProgressView().controlSize(.small); Text(status).font(.footnote) }
            } else if !status.isEmpty {
                Text(status).font(.footnote)
                    .foregroundStyle(isFailure ? Color.red : Color.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let url = resultURL {
                Button(L10n.t("在访达中显示", "Show in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }.buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fail(_ error: Error) {
        resultURL = nil
        busy = false
        isFailure = true
        status = error.localizedDescription
    }
    private func quickBackup() {
        do {
            guard !store.isReadOnlyProtected else { throw JournalPersistenceError.readOnlyProtected }
            let file = try store.repository.createVerifiedBackup(fallbackDatabase: store.database)
            resultURL = file
            isFailure = false
            status = L10n.t("快速备份已校验：仅日记与器材 JSON，不含照片或图标。", "Verified quick backup: journal and gear JSON only; no photos or logos.")
        } catch { fail(error) }
    }
    private func chooseFolder(_ title: String, _ message: String, canCreate: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = L10n.t("选择", "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = canCreate
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func newDirectory(_ parent: URL, _ prefix: String) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = UUID().uuidString.prefix(6)
        return parent.appendingPathComponent("\(prefix)-\(f.string(from: Date()))-\(suffix)", isDirectory: true)
    }
    private func exportBackup() {
        guard !busy, !store.isReadOnlyProtected,
              let parent = chooseFolder(L10n.t("完整备份存到哪里？", "Where should the backup be saved?"),
                  L10n.t("请选择日记库以外的位置。将在此新建含清单和照片的备份文件夹。",
                         "Choose a location outside your journal library. A new folder will hold the manifest and assets."), canCreate: true) else { return }
        let source = store.dataDirectoryURL
        let target = newDirectory(parent, "WetShaveJournal-Backup")
        do {
            let snapshot = try store.repository.backupSnapshot(fallbackDatabase: store.database)
            perform(restoring: false) { try PortableJournalBackup.export(journal: snapshot, from: source, to: target) }
        } catch { fail(error) }
    }
    private func restoreBackup() {
        guard !busy, let backup = chooseFolder(L10n.t("选择完整备份文件夹", "Select the full backup folder"),
            L10n.t("请选择包含 backup-manifest.json 的文件夹。快速备份 JSON 不适用于此操作。",
                   "Choose the folder containing backup-manifest.json, not a quick-backup JSON file."), canCreate: false),
              let parent = chooseFolder(L10n.t("选择恢复副本的存放位置", "Choose where to restore the copy"),
                   L10n.t("新建独立目录，不覆盖或切换当前日记，不触发同步。",
                          "Creates a separate folder. Does not replace or switch the current journal, or trigger sync."), canCreate: true) else { return }
        let target = newDirectory(parent, "WetShaveJournal-Restored")
        let current = store.dataDirectoryURL
        perform(restoring: true) { try PortableJournalBackup.restore(from: backup, to: target, protecting: current) }
    }
    private func perform(restoring: Bool, _ operation: @escaping @Sendable () throws -> PortableJournalBackup.Receipt) {
        busy = true
        resultURL = nil
        isFailure = false
        status = L10n.t("正在复制并校验文件…", "Copying and verifying files…")
        Task { @MainActor in
            do {
                let result = try await Task.detached(priority: .utility, operation: operation).value
                status = (restoring
                    ? L10n.t("已恢复到独立目录，当前日记未变。", "Restored to a separate folder. The current journal was not changed.")
                    : L10n.t("完整备份已校验。", "Full backup verified."))
                    + L10n.t(" \(result.entries) 条日记，\(result.photos) 张照片，\(result.logos) 个图标。",
                             " \(result.entries) entries, \(result.photos) photos, \(result.logos) logos.")
                resultURL = result.directory
                busy = false
            } catch { fail(error) }
        }
    }
}
