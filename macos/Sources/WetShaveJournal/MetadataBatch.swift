import Foundation
import SwiftUI

/// One job per library. A sheet observes the job but does not own its lifetime.
@MainActor
final class MetadataBatch: ObservableObject {
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var report: GearMetadataReview?
    @Published private(set) var running = false
    private var task: Task<Void, Never>?

    func start(
        _ targets: [GearMetadataTarget], store: JournalStore,
        recognizer: WebGearRecognizer = .shared
    ) {
        guard !running, report == nil, !store.isReadOnlyProtected else { return }
        guard !targets.isEmpty else {
            store.showToast(L10n.t("没有待补全的属性", "No missing attributes"))
            return
        }
        let config = store.aiConfig
        let directory = store.dataDirectoryURL
        running = true
        total = targets.count
        completed = 0
        task = Task { [weak store] in
            defer {
                running = false
                task = nil
            }
            do {
                var result = try await recognizer.supplementGearMetadata(targets: targets, config: config) {
                    [weak self] count in
                    await self?.advance(count)
                }
                try Task.checkCancellation()
                guard let store, store.dataDirectoryURL == directory else { return }
                let trusted = result.proposals.filter(\.canAutoApply)
                if !trusted.isEmpty {
                    do {
                        let outcome = try store.applyGearMetadata(trusted)
                        result.record(outcome)
                    } catch {
                        // Keep the full review so a disk failure never forces a second paid lookup.
                        result.stopReason = error.localizedDescription
                    }
                }
                report = result
                store.showToast(
                    L10n.t(
                        "补全结束，已写入 \(result.applied) 项，点「补全报告」查看",
                        "Filled \(result.applied) fields. Open the report for details."))
            } catch is CancellationError {
                return
            } catch {
                report = GearMetadataReview(
                    stopReason: KeychainStore.redactSecret(config.apiKey, in: error.localizedDescription))
            }
        }
    }

    private func advance(_ count: Int) { completed = count }
    func waitForCompletion() async { await task?.value }
    func cancel() { task?.cancel() }
    func clear() { if !running { report = nil } }
}

struct MetadataBatchButton: View {
    @ObservedObject var batch: MetadataBatch
    let start: () -> Void
    let showReport: () -> Void

    var body: some View {
        if batch.running {
            Button {
                batch.cancel()
            } label: {
                Label("\(batch.completed)/\(batch.total)", systemImage: "stop.circle")
            }
            .help(L10n.t("停止后台补全", "Cancel background lookup"))
        } else if batch.report != nil {
            Button(L10n.t("补全报告", "Review results"), action: showReport)
        } else {
            Button(action: start) {
                Label(L10n.t("补全缺失属性", "Fill Missing Attributes"), systemImage: "text.badge.plus")
            }
            .help(L10n.t("后台查询本分类，自动保存高可信结果，疑问项留待核对", "Fill trusted fields in this category in the background"))
        }
    }
}

enum MetadataRetry {
    /// One retry for transient errors only. Respect provider backoff or leave the batch for manual retry.
    static func delay(for error: AIClientError) -> TimeInterval? {
        switch error {
        case .httpError(429, _, _):
            let delay = error.retryAfterDelay ?? 5
            return delay.isFinite && delay <= 60 ? max(1, delay) : nil
        case .httpError(let status, _, _) where [408, 500, 502, 503, 504].contains(status):
            return 2
        case .transportError(let code, _)
        where [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotConnectToHost].contains(code):
            return 2
        default: return nil
        }
    }
}

extension GearMetadataReview {
    /// A second review of other fields must accept the base written by this same job.
    mutating func record(_ outcome: MetadataFillPlan) {
        applied = outcome.applied
        skipped = outcome.skipped
        appliedCandidates = outcome.written
        proposals.removeAll(where: \.canAutoApply)
        let bases = Dictionary(
            uniqueKeysWithValues: outcome.written
                .filter { $0.field == .soapBase }.map { ($0.item.id, $0.value) })
        for index in proposals.indices {
            if let base = bases[proposals[index].item.id] {
                proposals[index].item.soapBase = base
            }
        }
    }
}
