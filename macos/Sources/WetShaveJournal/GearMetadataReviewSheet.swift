import SwiftUI

struct GearMetadataReviewSheet: View {
    @EnvironmentObject private var store: JournalStore
    @Environment(\.dismiss) private var dismiss

    let targets: [GearMetadataTarget]
    var method: MetadataLookup = .catalog
    var batchReport: GearMetadataReview? = nil
    var onApplied: () -> Void = {}

    @State private var review = GearMetadataReview()
    @State private var selected: Set<String> = []
    @State private var completedCount = 0
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("补全器材资料", "Fill Gear Details"))
                .font(.title2.bold())

            if batchReport?.isCatalog ?? (method != .ai) {
                let fallback = batchReport?.usedAIFallback ?? (method == .catalogThenAI)
                Text(fallback
                     ? L10n.t("资料库优先，缺项再用 AI。核对版本后，仅保存勾选的空白项。",
                              "Catalogs first, AI for gaps. Check versions. Only checked blanks are saved.")
                     : L10n.t("WSDB · ShaveIndex  仅保存勾选的空白项。不同版本请核对包装。",
                              "WSDB · ShaveIndex  Only checked, empty fields will be saved. Check the label for variations."))
                    .font(.callout).foregroundStyle(.secondary)
            } else if batchReport != nil {
                DisclosureGroup(L10n.t("自动写入 \(review.applied) 项 · 跳过 \(review.skipped) 项", "Applied \(review.applied) · Skipped \(review.skipped)")) {
                    ScrollView {
                        ForEach(review.appliedCandidates) { proposal in
                            Text("\(proposal.item.canonicalDisplayName) · \(proposal.field.label) · \(proposal.value)")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(maxHeight: 90)
                }
            }
            if isLoading {
                ProgressView(value: Double(completedCount), total: Double(max(1, targets.count))) {
                    Text(L10n.t("正在查询器材 \(completedCount)/\(targets.count)", "Looking up gear \(completedCount)/\(targets.count)"))
                }
                Spacer()
            } else {
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if review.searchWasUnavailable {
                    Text(L10n.t("本次未能使用联网搜索。请检查当前通道的联网设置。", "Web search was unavailable. Check the current provider's search settings."))
                        .foregroundStyle(.secondary)
                }
                if !review.unavailableCatalogs.isEmpty {
                    Text(L10n.t("暂时无法查询 \(review.unavailableCatalogs.joined(separator: "、"))，可稍后重试。",
                                "Catalog unavailable: \(review.unavailableCatalogs.joined(separator: ", ")). Try again later."))
                        .foregroundStyle(.secondary)
                }
                if !review.catalogWarnings.isEmpty {
                    DisclosureGroup(L10n.t("\(review.catalogWarnings.count) 件资料或版本有差异，保留原值",
                                           "\(review.catalogWarnings.count) items or versions differ. Saved values are preserved.")) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(review.catalogWarnings.indices, id: \.self) { index in
                                    let warning = review.catalogWarnings[index]
                                    Link(warning.excerpt, destination: warning.url)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 72)
                    }
                }
                if !review.noMatch.isEmpty {
                    DisclosureGroup(L10n.t("\(review.noMatch.count) 件未匹配，核对品牌和型号后可重试",
                                           "No match for \(review.noMatch.count) items. Check brand and model.")) {
                        ScrollView { Text(review.noMatch.joined(separator: " · ")).textSelection(.enabled) }
                            .frame(maxHeight: 72)
                    }
                }
                if !review.failedProducts.isEmpty {
                    DisclosureGroup(L10n.t("\(review.failedProducts.count) 件查询失败", "\(review.failedProducts.count) lookups failed")) {
                        ScrollView { Text(review.failedProducts.joined(separator: " · ")).textSelection(.enabled) }
                            .frame(maxHeight: 72)
                    }
                }
                if review.unusedFields > 0 {
                    Text(L10n.t("\(review.unusedFields) 个字段没有得到可用建议", "No usable suggestion for \(review.unusedFields) fields"))
                        .foregroundStyle(.secondary)
                }

                if review.proposals.isEmpty {
                    Text(L10n.t("没有待核对的建议。", "No suggestions pending review."))
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            let groups = Dictionary(grouping: review.proposals) {
                                review.isCatalog ? $0.catalogsAgree : $0.canAutoApply
                            }
                            group(groups[true] ?? [], cited: true)
                            group(groups[false] ?? [], cited: false)
                        }
                        .padding(.trailing, 8)
                    }
                }
            }

            Divider()

            HStack {
                Button(L10n.t("关闭", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if batchReport != nil {
                    Button(L10n.t("清除报告", "Clear Report")) { onApplied(); dismiss() }
                }
                Spacer()
                Button(L10n.t("保存所选（\(selected.count)）", "Save Selected (\(selected.count))"), action: apply)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isLoading || selected.isEmpty || store.isReadOnlyProtected)
            }
        }
        .padding(20)
        .frame(width: 595, height: 500)
        .task { await load() }
    }

    @ViewBuilder
    private func group(_ proposals: [GearMetadataProposal], cited: Bool) -> some View {
        if !proposals.isEmpty {
            SectionCard {
                LazyVStack(alignment: .leading, spacing: 10) {
                    HStack {
                        let trustedLabel = review.isCatalog ? L10n.t("两库一致", "Both catalogs agree")
                                                            : L10n.t("高可信建议", "High-Confidence Suggestions")
                        Text(cited ? trustedLabel : L10n.t("待核对", "Needs Review"))
                            .font(.headline)
                            .foregroundStyle(cited ? Color.primary : ShaveTheme.amber)
                        Spacer()
                        let groups = Dictionary(grouping: proposals, by: \.fieldID)
                        let ids = Set(proposals.filter { $0.versionHint == nil && groups[$0.fieldID]?.count == 1 }.map(\.id))
                        let allSelected = ids.isSubset(of: selected)
                        Button(allSelected ? L10n.t("取消本组", "Deselect Group")
                               : cited ? L10n.t("全选", "Select All")
                               : L10n.t("全选本组", "Select This Group")) {
                            if allSelected {
                                selected.subtract(ids)
                            } else {
                                selected.formUnion(ids)
                            }
                        }
                        .controlSize(.small)
                        .disabled(ids.isEmpty)
                    }

                    ForEach(proposals) { proposal in
                        Toggle(isOn: Binding(
                            get: { selected.contains(proposal.id) },
                            set: { checked in
                                if checked {
                                    selected.subtract(proposals.filter { $0.fieldID == proposal.fieldID }.map(\.id))
                                    selected.insert(proposal.id)
                                }
                                else { selected.remove(proposal.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(proposal.item.canonicalDisplayName) · \(proposal.field.label)")
                                    .fontWeight(.semibold)
                                Text(proposal.field.productField?.display(proposal.value) ?? proposal.value)
                                if proposal.isAIFallback {
                                    Text(L10n.t("AI 联网补充", "AI web search")).foregroundStyle(.secondary)
                                }
                                if let hint = proposal.versionHint {
                                    Text(hint).foregroundStyle(ShaveTheme.amber)
                                }
                                if proposal.matchingSoapKey != nil {
                                    Text(L10n.t("沿用同款皂 · \(proposal.original)", "From matching soap · \(proposal.original)"))
                                        .foregroundStyle(.secondary)
                                } else if proposal.value != proposal.original {
                                    Text(proposal.original).foregroundStyle(.secondary)
                                }
                                ForEach(proposal.sourceLinks) { source in
                                    VStack(alignment: .leading, spacing: 2) {
                                        let host = source.url.host ?? source.url.absoluteString
                                        Link(source.contradicts ? L10n.t("冲突来源 · \(host)", "Conflicting source · \(host)") : host,
                                             destination: source.url)
                                        Text(source.excerpt).font(.callout).foregroundStyle(.secondary)
                                    }
                                }
                                if !proposal.unsupportedTerms.isEmpty {
                                    Text(L10n.t("原文未支持，已排除：\(proposal.unsupportedTerms.joined(separator: "、"))",
                                                "Excluded because absent from the excerpt: \(proposal.unsupportedTerms.joined(separator: ", "))"))
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .textSelection(.enabled)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
        }
    }

    private func load() async {
        if let batchReport {
            review = batchReport
            errorMessage = batchReport.stopReason
            isLoading = false
            return
        }
        guard !targets.isEmpty else {
            isLoading = false
            return
        }
        let config = store.aiConfig
        defer { isLoading = false }
        do {
            review = try await method.lookup(targets, config: config) { count in
                await MainActor.run { completedCount = count }
            }
            selected = Set(review.proposals.filter(\.canAutoApply).map(\.id))
            errorMessage = review.stopReason
        } catch is CancellationError {
            return
        } catch {
            errorMessage = KeychainStore.redactSecret(config.apiKey, in: error.localizedDescription)
        }
    }

    private func apply() {
        do {
            let result = try store.applyGearMetadata(review.proposals.filter { selected.contains($0.id) })
            onApplied()
            store.showToast(L10n.t("已补全 \(result.applied) 项，跳过 \(result.skipped) 项",
                                 "Filled \(result.applied) fields, skipped \(result.skipped)"), isLoading: false)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
