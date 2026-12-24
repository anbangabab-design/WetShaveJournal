import SwiftUI
import AppKit

@main
struct WetShaveJournalApp: App {
    @NSApplicationDelegateAdaptor(JournalAppDelegate.self) private var delegate
    @StateObject private var store = JournalStore()
    @StateObject private var updateService = UpdateService.shared

    var body: some Scene {
        WindowGroup("WetShaveJournal") {
            ContentView()
                .onAppear { delegate.store = store }
                .environmentObject(store)
                .environmentObject(updateService)
                .preferredColorScheme(store.appearanceMode.colorScheme)
                .frame(minWidth: 560, minHeight: 500)
        }
        .windowToolbarStyle(.unified(showsTitle: false))
        .defaultSize(width: 1240, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(L10n.t("检查更新…", "Check for Updates…")) {
                    Task { await updateService.checkForUpdates(manual: true, presentAlertOnNoUpdate: true) }
                }
                .disabled(updateService.isChecking)
            }
        }
    }
}

@MainActor
private final class JournalAppDelegate: NSObject, NSApplicationDelegate {
    weak var store: JournalStore?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store, store.hasUnsavedAIKey, let origin = store.aiConfig.credentialOrigin else {
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = L10n.t("退出前保存 API Key？", "Save your API key before quitting?")
        alert.informativeText = L10n.t(
            "存入本机钥匙串后，更新时也能继续使用。此操作会替换 \(origin.account) 原来保存的密钥。",
            "Save to this Mac’s Keychain for use after updates. This replaces any saved key for \(origin.account).")
        alert.addButton(withTitle: L10n.t("保存并退出", "Save & Quit"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L10n.t("不保存并退出", "Quit Without Saving"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if store.isAIKeySaved || store.saveAIKeyForEndpoint() { return .terminateNow }
            let failure = NSAlert()
            failure.messageText = L10n.t("密钥未能保存，已取消退出", "Key not saved. Quit cancelled.")
            failure.informativeText = store.keychainWarningMessage ?? ""
            failure.runModal()
            return .terminateCancel
        case .alertThirdButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }
}
