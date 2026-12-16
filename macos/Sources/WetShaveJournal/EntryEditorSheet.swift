import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct EntryEditorSheet: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    let editingEntry: JournalEntry?
    var draft: SOTDDraft? = nil
    var initialDate: Date? = nil
    var onSaved: ((JournalEntry) -> Void)? = nil

    // AI 一句话自然语言快速填表
    @State private var naturalInput: String = ""
    @State private var isParsingNatural: Bool = false
    @State private var naturalStatusMessage: String? = nil
    @State private var naturalStatusIsError: Bool = false

    // SOTD 多图挂载
    @State private var attachedHashes: [String] = []
    @State private var initialPersistedHashes: Set<String> = []
    @State private var initialCoverHash: String? = nil
    @State private var coverHash: String? = nil
    @State private var stagedPhotoDataByHash: [String: Data] = [:]
    @State private var stagedThumbByHash: [String: CGImage] = [:]
    @State private var isImportingPhotos: Bool = false
    @State private var isPhotoDropTargeted: Bool = false
    @State private var photoStatusMessage: String? = nil
    @State private var photoStatusIsError: Bool = false
    @State private var photoStatusIsWarning: Bool = false
    @State private var lightboxPresentation: PhotoLightboxPresentation? = nil

    @State private var date: Date = Date()
    @State private var razor: String = ""
    @State private var bladeBase: String = ""
    @State private var bladeUseCount: Int = 1
    @State private var brush: String = ""
    @State private var soap: String = ""
    @State private var bowlName: String = ""
    @State private var preShave: String = ""
    @State private var afterShave: String = ""

    @State private var loadingMethod: SoapLoadingMethod = .brushLoad
    @State private var latheringMode: LatheringMethod = .bowl
    @State private var afterShower: Bool = true
    @State private var hotTowel: Bool = false
    @State private var useAlum: Bool = true

    @State private var selectedPasses: [ShavePassType: String] = [
        .wtg: "",
        .atg: "",
        .pickup: ""
    ]
    @State private var shaveResult: ShaveResult?
    @State private var irritation: IrritationLevel?
    @State private var processNote: String = ""
    @State private var saveErrorMessage: String? = nil
    @State private var selectedGearBindings: [GearCategory: (text: String, item: GearItem)] = [:]

    @State private var initialized = false
    @State private var appliedRazorText = ""

    private func selectedGear(_ category: GearCategory, text: String) -> GearItem? {
        if let bound = selectedGearBindings[category], bound.text == text { return bound.item }
        return GearCatalogService.matchingItem(text, in: store.gearItems(for: category))
    }

    private var razorType: RazorType? {
        let text = razor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return selectedGear(.razor, text: text)?.razorType ?? RazorType(rawValue: text)
            ?? GearKnowledgeBase.inferRazorType(from: text) ?? .other
    }

    private var isAdjustableRazor: Bool {
        selectedGear(.razor, text: razor)?.isAdjustable ?? store.isRazorAdjustable(razor)
    }

    private var preferredAftershaves: [String] {
        guard let selectedSoap = selectedGear(.soap, text: soap) else { return [] }
        return GearCatalogService.matchingAftershaves(for: selectedSoap, in: store.gearItems(for: .afterShave)).map(\.id)
    }

    private func commitRazorChange() {
        let text = GearKnowledgeBase.normalizeKey(razor)
        guard text != appliedRazorText else { return }
        appliedRazorText = text
        synchronizeRazorEquipment()
    }

    private func synchronizeRazorEquipment() {
        let required = razorType?.matchingBladeType
        let currentBlade = selectedGear(.blade, text: bladeBase)?.bladeType
            ?? GearKnowledgeBase.inferBladeType(from: bladeBase)
        if razorType == .straight || (required != nil && currentBlade != required) {
            bladeBase = ""
            bladeUseCount = 1
            selectedGearBindings[.blade] = nil
        }
        if !isAdjustableRazor { selectedPasses = selectedPasses.mapValues { _ in "" } }
    }

    private func setLathering(_ method: LatheringMethod) {
        latheringMode = method
        if method != .bowl {
            bowlName = ""
            selectedGearBindings[.bowl] = nil
        }
    }

    var body: some View {
        let _ = store.language
        VStack(spacing: 0) {
            // 顶部栏
            HStack {
                Text(editingEntry == nil ? L10n.t("记录今日 SOTD", "New SOTD") : L10n.t("编辑 SOTD", "Edit SOTD"))
                    .font(.system(size: 20, weight: .bold))
                Spacer()
                DatePicker(L10n.t("日期", "Date"), selection: $date, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // AI 功能 ②：一句话自然语言快速记 SOTD
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            HStack(spacing: 7) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 13))
                                    .foregroundStyle(ShaveTheme.accent)
                                TextField(
                                    L10n.t(
                                        "一句话快速记 SOTD：如「浴后热敷，黑鸟钛配俄纸第2次，Shavemac 26刷，MDC苦艾Fizz碗起，顺逆补无痛BBS」",
                                        "Quick SOTD sentence: e.g., Post-shower hot towel, Blackbird Ti + Nacet 2nd, Shavemac 26mm, MDC Absinthe bowl lather, WTG/ATG/Pickup painless BBS"
                                    ),
                                    text: $naturalInput
                                )
                                .textFieldStyle(.plain)
                                .font(.system(size: 13))
                                .onSubmit {
                                    if !naturalInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isParsingNatural {
                                        Task { await runNaturalLanguageParse() }
                                    }
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8.5)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ShaveTheme.cardBackground(scheme)))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(ShaveTheme.accent.opacity(0.32), lineWidth: 1))

                            Button {
                                Task { await runNaturalLanguageParse() }
                            } label: {
                                HStack(spacing: 5) {
                                    if isParsingNatural {
                                        ProgressView().controlSize(.small)
                                    }
                                    Text(isParsingNatural ? L10n.t("解析中...", "Parsing...") : L10n.t("AI 解析填表", "AI Parse"))
                                        .font(.system(size: 13, weight: .semibold))
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ShaveTheme.accent)
                            .disabled(isParsingNatural || naturalInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if let msg = naturalStatusMessage {
                            Text(msg)
                                .font(.system(size: 12))
                                .foregroundStyle(naturalStatusIsError ? ShaveTheme.amber : ShaveTheme.forest)
                                .padding(.leading, 4)
                        }
                    }

                    // SOTD 照片附件区（支持多选、拖拽、⌘V 粘贴、主图、移除与灯箱预览）
                    photoAttachmentSection

                    preparationSection
                    coreShaveSection
                    aftercareSection
                    evaluationSection
                }
                .padding(22)
            }

            Divider()

            if let errMsg = saveErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(ShaveTheme.crimson)
                    Text(errMsg)
                        .font(.system(size: 12.5))
                        .foregroundStyle(ShaveTheme.crimson)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 22)
                .padding(.top, 10)
            }

            HStack(spacing: 16) {
                Spacer()
                Button(L10n.t("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(editingEntry == nil ? L10n.t("保存日记", "Save Entry") : L10n.t("更新日记", "Update Entry")) {
                    saveEntry()
                }
                .buttonStyle(.borderedProminent)
                .tint(ShaveTheme.accent)
                .keyboardShortcut(.defaultAction)
                .disabled(razor.trimmingCharacters(in: .whitespaces).isEmpty || store.isReadOnlyProtected || isImportingPhotos)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .frame(minWidth: 540, idealWidth: 720, maxWidth: .infinity,
               minHeight: 340, idealHeight: min(760, (NSScreen.main?.visibleFrame.height ?? 840) - 100), maxHeight: .infinity)
        .onAppear {
            if !initialized {
                loadInitialValues()
                appliedRazorText = GearKnowledgeBase.normalizeKey(razor)
                initialized = true
            }
        }
        .background {
            PhotoKeyEventScope { event in handlePhotoPasteKey(event) }
        }
        .sheet(item: $lightboxPresentation) { presentation in
            PhotoLightboxView(presentation: presentation)
                .environmentObject(store)
        }
    }

    private func editorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(ShaveTheme.cardBackground(scheme), in: RoundedRectangle(cornerRadius: 15))
    }

    private var preparationSection: some View {
        editorSection(L10n.t("须前", "Pre-Shave")) {
            HStack(spacing: 20) {
                Toggle(L10n.t("浴后", "Post-Shower"), isOn: $afterShower)
                Toggle(L10n.t("热敷", "Hot Towel"), isOn: $hotTowel)
            }
            .toggleStyle(.checkbox)
            GearAutocompleteField(
                title: L10n.t("须前产品", "Pre-Shave Product"),
                category: .preShave,
                text: $preShave,
                placeholder: L10n.t("选填...", "Optional..."),
                onSelectItem: { selected, inserted in
                    selectedGearBindings[.preShave] = (inserted, selected)
                }
            )
        }
    }

    private var coreShaveSection: some View {
        let optionalBowl = latheringMode != .bowl && bowlName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return editorSection(L10n.t("过程", "Shave")) {
            GearAutocompleteField(
                title: GearCategory.razor.singularName,
                category: .razor,
                text: $razor,
                placeholder: L10n.t("搜索或输入剃须刀...", "Search or enter razor..."),
                onEditingEnded: commitRazorChange,
                onSelectItem: { selected, inserted in
                    selectedGearBindings[.razor] = (inserted, selected)
                    commitRazorChange()
                }
            )

            if razorType?.requiresBlade != false {
                VStack(alignment: .leading, spacing: 8) {
                    GearAutocompleteField(
                        title: GearCategory.blade.singularName,
                        category: .blade,
                        text: $bladeBase,
                        placeholder: L10n.t("搜索或输入刀片...", "Search or enter blade..."),
                        requiredBladeType: razorType?.matchingBladeType,
                        onSelectItem: { selected, inserted in
                            selectedGearBindings[.blade] = (inserted, selected)
                            bladeUseCount = store.suggestedNextUseCount(forBlade: inserted)
                        }
                    )

                    HStack(spacing: 12) {
                        Text(L10n.t("使用次数", "Use Count"))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)

                        Stepper(value: $bladeUseCount, in: 1...50) {
                            Text(L10n.isEnglish ? L10n.ordinal(bladeUseCount) : "第 \(bladeUseCount) 次 (\(L10n.ordinal(bladeUseCount)))")
                                .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(ShaveTheme.accent)
                        }

                        Button {
                            bladeUseCount = 1
                        } label: {
                            Label(L10n.t("换新刀片 (1st)", "Fresh Blade (1st)"), systemImage: "arrow.counterclockwise")
                                .font(.system(size: 12.5))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.leading, 2)
                }
            }

            GearAutocompleteField(
                title: GearCategory.brush.singularName,
                category: .brush,
                text: $brush,
                placeholder: L10n.t("搜索或输入剃须刷...", "Search or enter brush..."),
                onSelectItem: { selected, inserted in
                    selectedGearBindings[.brush] = (inserted, selected)
                }
            )
            GearAutocompleteField(
                title: GearCategory.soap.singularName,
                category: .soap,
                text: $soap,
                placeholder: L10n.t("搜索或输入剃须皂...", "Search or enter soap..."),
                onSelectItem: { selected, inserted in
                    selectedGearBindings[.soap] = (inserted, selected)
                }
            )
            GearAutocompleteField(
                title: GearCategory.bowl.singularName,
                category: .bowl,
                text: Binding(
                    get: { bowlName },
                    set: { value in
                        bowlName = value
                        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { latheringMode = .bowl }
                    }
                ),
                placeholder: optionalBowl ? L10n.t("脸起/手起可留空", "Optional for face or hand lather") : L10n.t("选填...", "Optional..."),
                onSelectItem: { selected, inserted in
                    selectedGearBindings[.bowl] = (inserted, selected)
                }
            )
            .opacity(optionalBowl ? 0.72 : 1)
            methodChoices(L10n.t("取皂方式", "Loading"), options: SoapLoadingMethod.allCases,
                          selection: Binding(get: { loadingMethod }, set: {
                              loadingMethod = $0
                              if $0 == .scoop { latheringMode = .bowl }
                          }), label: { $0.displayName })
            methodChoices(L10n.t("起泡方式", "Lathering"), options: LatheringMethod.allCases,
                          selection: Binding(get: { latheringMode }, set: setLathering),
                          label: { $0.shortDisplayName })
        }
    }

    private func methodChoices<Option: Hashable>(_ title: String, options: [Option],
                                                  selection: Binding<Option>, label: @escaping (Option) -> String) -> some View {
        HStack(spacing: 7) {
            Text(title).font(.subheadline).frame(width: 90, alignment: .leading)
            ForEach(options, id: \.self) { option in
                let selected = selection.wrappedValue == option
                Button {
                    selection.wrappedValue = option
                } label: {
                    HStack(spacing: 4) {
                        if selected { Image(systemName: "checkmark") }
                        Text(label(option))
                    }
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(selected ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme), in: Capsule())
                    .foregroundStyle(selected ? ShaveTheme.accent : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label(option))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var aftercareSection: some View {
        editorSection(L10n.t("须后", "Post-Shave")) {
            Toggle(L10n.t("明矾", "Alum Block"), isOn: $useAlum).toggleStyle(.checkbox)
            GearAutocompleteField(
                title: L10n.t("须后水/乳", "Aftershave / Balm"),
                category: .afterShave,
                text: $afterShave,
                placeholder: L10n.t("选填...", "Optional..."),
                preferredIDs: preferredAftershaves,
                onSelectItem: { selected, inserted in
                    selectedGearBindings[.afterShave] = (inserted, selected)
                }
            )
        }
    }

    private var evaluationSection: some View {
        editorSection(L10n.t("评价", "Review")) {
            if isAdjustableRazor {
                TagPill(text: L10n.t("可调刀", "Adjustable"), color: ShaveTheme.accent)
            }
            HStack(alignment: .top, spacing: 10) {
                ForEach(ShavePassType.allCases) { pass in
                    let isOn = selectedPasses[pass] != nil
                    VStack(spacing: 7) {
                        Button {
                            if isOn {
                                selectedPasses.removeValue(forKey: pass)
                            } else {
                                selectedPasses[pass] = ""
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 13.5))
                                Text(pass.displayName)
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 40)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isOn ? ShaveTheme.accent : ShaveTheme.subtleSurface(scheme))
                            )
                            .foregroundStyle(isOn ? Color.white : .primary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(Rectangle())

                        if isAdjustableRazor {
                            if isOn {
                                HStack(spacing: 5) {
                                    Text(L10n.t("档位", "Set"))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    TextField("5", text: Binding(
                                        get: { selectedPasses[pass] ?? "" },
                                        set: { selectedPasses[pass] = $0 }
                                    ))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 13, design: .monospaced))
                                    .frame(width: 58)
                                }
                                .frame(height: 28)
                            } else {
                                Color.clear.frame(height: 28)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("剃须效果", "Closeness"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Picker("Closeness", selection: $shaveResult) {
                        Text(L10n.t("未评", "—")).tag(ShaveResult?.none)
                        ForEach(ShaveResult.allCases) { r in
                            Text(r.displayName).tag(Optional(r))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 250)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.t("刺激程度", "Comfort"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Picker("Comfort", selection: $irritation) {
                        Text(L10n.t("未评", "—")).tag(IrritationLevel?.none)
                        ForEach(IrritationLevel.allCases) { l in
                            Text(l.displayName).tag(Optional(l))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("备注（选填）", "Notes (Optional)"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                TextField(L10n.t("例如：有血点、泡沫偏干...", "e.g., weeper, dry lather..."), text: $processNote)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13.5))
            }
        }
    }

    private var effectiveCoverHash: String? {
        if let coverHash, attachedHashes.contains(coverHash) { return coverHash }
        return attachedHashes.first
    }

    private var photoAttachmentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ShaveTheme.accent)
                    Text(L10n.t("SOTD 照片", "SOTD Photos"))
                        .font(.system(size: 14, weight: .semibold))
                    if !attachedHashes.isEmpty {
                        TagPill(text: "\(attachedHashes.count)", neutral: true)
                            .fixedSize()
                    }
                    if isImportingPhotos {
                        ProgressView()
                            .controlSize(.small)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 7) {
                        Button {
                            pickPhotoFiles()
                        } label: {
                            Label(L10n.t("选择照片", "Add Photos"), systemImage: "photo.badge.plus")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isImportingPhotos)

                        Button {
                            _ = pastePhotosFromClipboard(showEmptyHint: true)
                        } label: {
                            Label(L10n.t("粘贴", "Paste"), systemImage: "doc.on.clipboard")
                                .fixedSize()
                                .font(.system(size: 12.5))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isImportingPhotos)

                    }
                }

                if attachedHashes.isEmpty {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(ShaveTheme.accentSoft)
                                .frame(width: 38, height: 38)
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(ShaveTheme.accent)
                        }

                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(L10n.t("添加今日 SOTD 实拍照片", "Attach SOTD Photos"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(L10n.t(
                                "支持多选文件、拖拽多张照片到此处，或直接按 ⌘V 粘贴",
                                "Pick multiple files, drag & drop photos here, or press ⌘V to paste."
                            ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        pickPhotoFiles()
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(attachedHashes.enumerated()), id: \.element) { idx, hash in
                                let isCover = (hash == effectiveCoverHash)
                                entryEditorPhotoTile(
                                    hash: hash,
                                    index: idx,
                                    isCover: isCover
                                )
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    Text(L10n.t(
                        "入库照片为最长边 2048 px 的 JPEG 副本。高分辨率原片请另存；移除仅解除关联。",
                        "The library stores JPEG copies up to 2048 px on the long edge. Keep your high-resolution originals separately. Removing an attachment only unlinks it."
                    ))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isPhotoDropTargeted ? ShaveTheme.accentSoft : ShaveTheme.cardBackground(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isPhotoDropTargeted ? ShaveTheme.accent : ShaveTheme.cardBorder(scheme).opacity(0.8),
                        style: StrokeStyle(lineWidth: isPhotoDropTargeted ? 1.6 : 1, dash: attachedHashes.isEmpty || isPhotoDropTargeted ? [5, 4] : [])
                    )
            )
            .onDrop(of: [.fileURL, .image], isTargeted: $isPhotoDropTargeted) { providers in
                handlePhotoDrop(providers: providers)
            }

            if let msg = photoStatusMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: photoStatusIsError
                        ? "exclamationmark.triangle.fill"
                        : (photoStatusIsWarning ? "info.circle.fill" : "checkmark.circle.fill"))
                        .font(.system(size: 12))
                        .foregroundStyle(photoStatusIsError
                            ? ShaveTheme.crimson
                            : (photoStatusIsWarning ? ShaveTheme.amber : ShaveTheme.forest))
                        .padding(.top, 1)
                    Text(msg)
                        .font(.system(size: 12))
                        .foregroundStyle(photoStatusIsError
                            ? ShaveTheme.crimson
                            : (photoStatusIsWarning ? ShaveTheme.amber : ShaveTheme.forest))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 4)
            }
        }
    }

    private func entryEditorPhotoTile(
        hash: String,
        index: Int,
        isCover: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                StoredPhotoThumbnailLoader(hash: hash, stagedThumbnail: stagedThumbByHash[hash], pixels: 240) { state in
                    switch state {
                    case .loading:
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(ShaveTheme.subtleSurface(scheme))
                            ProgressView().controlSize(.small)
                        }
                        .frame(width: 112, height: 96)

                    case .ready(let cgImage):
                        Button {
                            openLightbox(at: index)
                        } label: {
                            Color.clear
                                .frame(width: 112, height: 96)
                                .overlay {
                                    Image(decorative: cgImage, scale: 1.0)
                                        .resizable()
                                        .interpolation(.high)
                                        .scaledToFill()
                                }
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("点击打开灯箱查看大图", "Open in Lightbox"))

                    case .pendingSync:
                        PendingSyncPhotoTile(width: 112, height: 96)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isCover {
                        HStack(spacing: 3) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 8.5))
                            Text(L10n.t("主图", "Cover"))
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.black.opacity(0.66)))
                        .padding(5)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(
                            ShaveTheme.cardBorder(scheme),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                )

                Button {
                    removeAttachedPhoto(hash)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.black.opacity(0.64)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(5)
                .help(L10n.t("移除附件（保留库中的 JPEG 副本）", "Remove attachment (keeps the library JPEG)"))
            }

            HStack(spacing: 4) {
                Button {
                    setAsCover(hash)
                } label: {
                    HStack(spacing: 2.5) {
                        Image(systemName: isCover ? "star.fill" : "star")
                            .font(.system(size: 9.5))
                        Text(isCover ? L10n.t("主图", "Cover") : L10n.t("设主图", "Cover"))
                            .font(.system(size: 10.5, weight: isCover ? .semibold : .medium))
                    }
                    .foregroundStyle(isCover ? ShaveTheme.accent : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(isCover ? ShaveTheme.accentSoft : ShaveTheme.subtleSurface(scheme)))
                }
                .buttonStyle(.plain)
                .disabled(isCover)

            }
            .frame(width: 112)
        }
        .contextMenu {
            Button {
                openLightbox(at: index)
            } label: {
                Label(L10n.t("查看大图", "Open in Lightbox"), systemImage: "arrow.up.left.and.arrow.down.right")
            }
            if !isCover {
                Button {
                    setAsCover(hash)
                } label: {
                    Label(L10n.t("设为封面主图", "Set as Cover"), systemImage: "star")
                }
            }
            Divider()
            Button(role: .destructive) {
                removeAttachedPhoto(hash)
            } label: {
                Label(L10n.t("移除附件", "Remove Attachment"), systemImage: "trash")
            }
        }
    }

    private func openLightbox(at index: Int) {
        let cover = effectiveCoverHash
        let items: [LightboxPhotoItem] = attachedHashes.map { hash in
            if let data = stagedPhotoDataByHash[hash] {
                return LightboxPhotoItem(id: hash, source: .staged(hash: hash, jpegData: data), isCover: hash == cover)
            }
            return LightboxPhotoItem(id: hash, source: .stored(hash: hash), isCover: hash == cover)
        }
        let dateStr = JournalDateFormatter.isoDay.string(from: date)
        lightboxPresentation = PhotoLightboxPresentation(
            items: items,
            initialIndex: index,
            title: "SOTD · \(dateStr)"
        )
    }

    private func setAsCover(_ hash: String) {
        guard let idx = attachedHashes.firstIndex(of: hash) else { return }
        coverHash = hash
        if idx > 0 {
            attachedHashes.remove(at: idx)
            attachedHashes.insert(hash, at: 0)
        }
    }

    private func removeAttachedPhoto(_ hash: String) {
        attachedHashes.removeAll { $0 == hash }
        stagedPhotoDataByHash.removeValue(forKey: hash)
        stagedThumbByHash.removeValue(forKey: hash)
        if coverHash == hash {
            coverHash = attachedHashes.first
        }
    }

    private func handlePhotoPasteKey(_ event: NSEvent) -> NSEvent? {
        guard lightboxPresentation == nil, !isImportingPhotos,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command],
              event.charactersIgnoringModifiers?.lowercased() == "v",
              PhotoInputHelper.hasClipboardImageWithoutPlainText(),
              pastePhotosFromClipboard(showEmptyHint: false) else { return event }
        return nil
    }

    private func pickPhotoFiles() {
        let urls = PhotoInputHelper.pickMultiplePhotoURLs(title: L10n.t("选择 SOTD 照片", "Choose SOTD Photos"))
        guard !urls.isEmpty else { return }
        importPhotoPayloads(urls.map { .fileURL($0) })
    }

    @discardableResult
    private func pastePhotosFromClipboard(showEmptyHint: Bool) -> Bool {
        let payloads = PhotoInputHelper.clipboardPhotoPayloads()
        if !payloads.isEmpty {
            importPhotoPayloads(payloads)
            return true
        }
        if showEmptyHint {
            photoStatusIsError = false
            photoStatusIsWarning = true
            photoStatusMessage = L10n.t("剪贴板中当前没有图片，请先截图或复制照片后再按 ⌘V", "No image in clipboard. Copy a photo or screenshot first, then press ⌘V.")
        }
        return false
    }

    private func handlePhotoDrop(providers: [NSItemProvider]) -> Bool {
        PhotoInputHelper.extractDroppedPayloads(from: providers) { payloads in
            Task { @MainActor in
                if payloads.isEmpty {
                    photoStatusIsError = false
                    photoStatusIsWarning = true
                    photoStatusMessage = L10n.t("未检测到可导入的图片文件", "No supported image files found in drop")
                } else {
                    importPhotoPayloads(payloads)
                }
            }
        }
    }

    private func importPhotoPayloads(_ payloads: [PhotoImportPayload]) {
        guard !payloads.isEmpty else { return }
        isImportingPhotos = true
        let storage = store.photoStorage
        Task {
            let outcome = await PhotoInputHelper.preparePayloads(payloads, using: storage, thumbPixels: 240)
            await MainActor.run {
                isImportingPhotos = false
                var addedCount = 0
                var duplicateCount = 0
                for prepared in outcome.photos {
                    if !store.isLocalPhotoPresent(hash: prepared.hash) {
                        stagedPhotoDataByHash[prepared.hash] = prepared.jpegData
                    }
                    if let thumb = prepared.thumbnail {
                        stagedThumbByHash[prepared.hash] = thumb
                    }
                    if !attachedHashes.contains(prepared.hash) {
                        attachedHashes.append(prepared.hash)
                        if coverHash == nil {
                            coverHash = prepared.hash
                        }
                        addedCount += 1
                    } else {
                        duplicateCount += 1
                    }
                }

                if addedCount > 0 {
                    photoStatusIsError = false
                    photoStatusIsWarning = outcome.failedCount > 0
                    if outcome.failedCount > 0 {
                        photoStatusMessage = L10n.t(
                            "已挂载 \(addedCount) 张照片（\(outcome.failedCount) 张读取失败）",
                            "Attached \(addedCount) photo(s) (\(outcome.failedCount) failed)."
                        )
                    } else {
                        photoStatusMessage = L10n.t(
                            "已挂载 \(addedCount) 张照片（保存时落盘入库）",
                            "Attached \(addedCount) photo(s) (saved on submit)."
                        )
                    }
                } else if outcome.failedCount > 0 {
                    photoStatusIsError = true
                    photoStatusIsWarning = false
                    photoStatusMessage = L10n.t("无法读取所选图片文件，请尝试其他照片格式", "Could not read selected image file(s).")
                } else if duplicateCount > 0 {
                    photoStatusIsError = false
                    photoStatusIsWarning = true
                    photoStatusMessage = L10n.t("所选照片已在当前日记附件中，无需重复添加", "Selected photo(s) are already attached to this entry.")
                }
            }
        }
    }

    private func runNaturalLanguageParse() async {
        let sentence = naturalInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return }

        guard store.aiConfig.isReady else {
            naturalStatusIsError = true
            naturalStatusMessage = L10n.t("请先在「外观与设置 → AI 识别接口」中启用并填写 API Key", "Please enable and configure your AI API key in Settings first.")
            return
        }

        isParsingNatural = true
        naturalStatusMessage = nil
        defer { isParsingNatural = false }

        do {
            let parsed = try await WebGearRecognizer.shared.parseNaturalLanguageSOTD(
                sentence: sentence,
                catalog: store.catalogNamesByCategory(),
                aiConfig: store.aiConfig
            )
            if let v = parsed.razor { razor = v }
            if let v = parsed.blade {
                bladeBase = v
                if let cnt = parsed.bladeUseCount {
                    bladeUseCount = max(1, min(50, cnt))
                } else {
                    bladeUseCount = store.suggestedNextUseCount(forBlade: v)
                }
            } else if let cnt = parsed.bladeUseCount {
                bladeUseCount = max(1, min(50, cnt))
            }
            if let v = parsed.brush { brush = v }
            if let v = parsed.soap { soap = v }
            if let v = parsed.bowl {
                bowlName = v
                if !v.isEmpty { latheringMode = .bowl }
            }
            if let v = parsed.preShave { preShave = v }
            if let v = parsed.afterShave { afterShave = v }
            if let m = parsed.loadingMethod {
                loadingMethod = m
                if m == .scoop { latheringMode = .bowl }
            }
            if let l = parsed.latheringMethod { setLathering(l) }
            if let h = parsed.hotTowel { hotTowel = h }
            if let a = parsed.afterShower { afterShower = a }
            if let al = parsed.useAlum { useAlum = al }
            if !parsed.passes.isEmpty {
                var newMap: [ShavePassType: String] = [:]
                for step in parsed.passes { newMap[step.pass] = step.setting }
                selectedPasses = newMap
            }
            if let r = parsed.result { shaveResult = r }
            if let i = parsed.irritation { irritation = i }
            if let n = parsed.note { processNote = n }

            appliedRazorText = GearKnowledgeBase.normalizeKey(razor)
            synchronizeRazorEquipment()
            naturalStatusIsError = false
            naturalStatusMessage = L10n.t("AI 已解析并填入表单，请核对后保存", "Parsed and filled form — please review before saving.")
        } catch {
            naturalStatusIsError = true
            naturalStatusMessage = L10n.t("AI 解析失败：\(error.localizedDescription)", "AI parse failed: \(error.localizedDescription)")
        }
    }

    private func loadInitialValues() {
        if let e = editingEntry {
            let existingPhotos = store.entryPhotoSet(for: e.id)
            let orderedPhotos = existingPhotos.orderedActiveHashes
            attachedHashes = orderedPhotos
            initialPersistedHashes = Set(orderedPhotos)
            coverHash = existingPhotos.effectiveCover
            initialCoverHash = existingPhotos.effectiveCover

            date = e.parsedDate ?? Date()
            razor = e.primaryRazor
            let bladeParsed = GearKnowledgeBase.parseBladeUsage(e.primaryBlade)
            bladeBase = bladeParsed.baseName
            bladeUseCount = bladeParsed.useCount ?? 1
            brush = e.brush
            soap = e.soap
            bowlName = e.bowl
            preShave = e.preShave == "无" ? "" : e.preShave
            afterShave = e.afterShave == "无" ? "" : e.afterShave

            if let lm = LatheringMethod(rawValue: e.pureLatheringMethod) {
                latheringMode = lm
            } else {
                latheringMode = bowlName.isEmpty ? .face : .bowl
            }

            if let m = SoapLoadingMethod(rawValue: e.loadingMethod) {
                loadingMethod = m
            } else if e.loadingMethod == "涂取" {
                loadingMethod = .apply
            }

            afterShower = e.afterShower.hasPrefix("是")
            hotTowel = e.hotTowel
            useAlum = e.alum.hasPrefix("是")

            let parsed = JournalStore.parseProcess(e.processText)
            selectedPasses = [:]
            for step in parsed.passes {
                selectedPasses[step.pass] = step.setting
            }
            if let res = parsed.result { shaveResult = res }
            if let irr = parsed.irritation { irritation = irr }
            processNote = parsed.note
            return
        }

        if let prefilledDate = initialDate {
            date = prefilledDate
        }

        if let d = draft {
            razor = d.razor
            bladeBase = d.blade
            if !d.blade.isEmpty {
                bladeUseCount = store.suggestedNextUseCount(forBlade: d.blade)
            }
            brush = d.brush
            soap = d.soap
            bowlName = d.bowl
            preShave = d.preShave
            afterShave = d.afterShave
            latheringMode = d.bowl.isEmpty ? .face : .bowl
            return
        }

        if let defaults = JournalDefaults(entries: store.database.entries, on: date) {
            let latest = defaults.source
            afterShower = latest.afterShower.hasPrefix("是")
            hotTowel = latest.hotTowel
            useAlum = latest.alum.hasPrefix("是")
            loadingMethod = SoapLoadingMethod(rawValue: latest.loadingMethod) ?? .brushLoad
            let process = defaults.process
            if !process.passes.isEmpty {
                selectedPasses = Dictionary(process.passes.map { ($0.pass, $0.setting) }, uniquingKeysWith: { _, last in last })
            }
            shaveResult = process.result
            irritation = process.irritation
            preShave = latest.preShave == "无" ? "" : latest.preShave
            afterShave = latest.afterShave == "无" ? "" : latest.afterShave
            bowlName = latest.bowl
            if let lm = LatheringMethod(rawValue: latest.pureLatheringMethod) {
                latheringMode = lm
            }
        }
    }

    private func buildProcessString() -> String {
        let orderedPasses = ShavePassType.allCases.compactMap { p -> PassStep? in
            guard let setting = selectedPasses[p] else { return nil }
            return PassStep(pass: p, setting: setting)
        }
        let parsed = ParsedProcess(passes: orderedPasses, result: shaveResult, irritation: irritation, note: processNote)
        return parsed.formattedString(isAdjustable: isAdjustableRazor)
    }

    private func saveEntry() {
        commitRazorChange()
        saveErrorMessage = nil
        let dateStr = JournalDateFormatter.isoDay.string(from: date)
        let bladeValue: String = {
            let trimmed = bladeBase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "" }
            return "\(trimmed) \(L10n.ordinal(bladeUseCount))"
        }()

        let cleanBowl = bowlName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPre = preShave.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAfter = afterShave.trimmingCharacters(in: .whitespacesAndNewlines)

        let fields = JournalEntry.buildMergedFields(
            existingEntry: editingEntry,
            dateStr: dateStr,
            razor: razor.trimmingCharacters(in: .whitespacesAndNewlines),
            blade: bladeValue,
            brush: brush.trimmingCharacters(in: .whitespacesAndNewlines),
            soap: soap.trimmingCharacters(in: .whitespacesAndNewlines),
            bowl: cleanBowl,
            preShave: cleanPre,
            afterShave: cleanAfter,
            afterShower: afterShower,
            hotTowel: hotTowel,
            useAlum: useAlum,
            processText: buildProcessString(),
            loadingMethod: loadingMethod.rawValue,
            latheringMethod: latheringMode.rawValue
        )

        let entry = JournalEntry(
            id: editingEntry?.id ?? "local-\(UUID().uuidString)",
            date: dateStr,
            fields: fields,
            sourceFingerprint: editingEntry?.sourceFingerprint,
            locallyModified: true
        )
        let currentFieldValues: [GearCategory: String] = [
            .razor: razor.trimmingCharacters(in: .whitespacesAndNewlines),
            .blade: bladeBase.trimmingCharacters(in: .whitespacesAndNewlines),
            .brush: brush.trimmingCharacters(in: .whitespacesAndNewlines),
            .soap: soap.trimmingCharacters(in: .whitespacesAndNewlines),
            .bowl: cleanBowl,
            .preShave: cleanPre,
            .afterShave: cleanAfter
        ]
        let activeBindings: [(category: GearCategory, insertedText: String, item: GearItem)] = selectedGearBindings.compactMap { cat, pair in
            guard let current = currentFieldValues[cat], current == pair.text else { return nil }
            return (cat, pair.text, pair.item)
        }

        let currentPhotoSet = Set(attachedHashes)
        let addedHashes = attachedHashes.filter { !initialPersistedHashes.contains($0) }
        let removedHashes = Array(initialPersistedHashes.subtracting(currentPhotoSet)).sorted()
        let nextCover = effectiveCoverHash
        let coverUpdate: String? = (nextCover != initialCoverHash) ? nextCover : nil
        let photoPatch = PhotoAttachmentPatch(
            addedHashes: addedHashes,
            removedHashes: removedHashes,
            coverHash: coverUpdate
        )
        let stagedToPersist: [(hash: String, data: Data)] = attachedHashes.compactMap { hash in
            guard let data = stagedPhotoDataByHash[hash] else { return nil }
            return (hash: hash, data: data)
        }

        switch store.upsertEntry(
            entry,
            selectedGearBindings: activeBindings,
            photoPatch: photoPatch,
            stagedPhotos: stagedToPersist
        ) {
        case .success:
            store.showToast(L10n.t("已保存 SOTD 日记", "Saved SOTD entry"), isLoading: false)
            onSaved?(entry)
            dismiss()
        case .failure(let error):
            saveErrorMessage = error.localizedDescription
        }
    }
}

struct GearAutocompleteField: View {
    @EnvironmentObject var store: JournalStore
    @Environment(\.colorScheme) private var scheme

    let title: String
    let category: GearCategory
    @Binding var text: String
    var placeholder: String
    var requiredBladeType: BladeType? = nil
    var preferredIDs: [String] = []
    var onEditingEnded: (() -> Void)? = nil
    var onSelectItem: ((GearItem, String) -> Void)? = nil

    @State private var isExpanded: Bool = false
    @State private var menuSort: GearSortMode = .usageCount
    @State private var showQuickCreateAlert: Bool = false
    @State private var newItemName: String = ""
    @State private var newItemBrand: String = ""
    @State private var quickCreateError: String? = nil
    @FocusState private var isFocused: Bool

    private var candidates: [GearItem] {
        let matches = GearCatalogService.searchCandidates(in: allItems, query: text)
        let first = preferredIDs.compactMap { id in matches.first { $0.id == id } }
        return Array((first + matches.filter { !preferredIDs.contains($0.id) }).prefix(8))
    }

    private var allItems: [GearItem] {
        let items = store.gearItems(for: category)
        guard let requiredBladeType else { return items }
        return items.filter { $0.bladeType == requiredBladeType }
    }

    private func closeSuggestions() {
        isExpanded = false
        isFocused = false
    }

    private func select(_ item: GearItem) {
        let inserted = GearCatalogService.autocompleteInsertText(for: item, in: store.gearItems(for: category))
        text = inserted
        onSelectItem?(item, inserted)
        closeSuggestions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 90, alignment: .leading)
                HStack(spacing: 6) {
                    TextField(placeholder, text: $text)
                        .textFieldStyle(.plain)
                        .accessibilityLabel(title)
                        .font(.system(size: 13.5))
                        .focused($isFocused)
                        .onChange(of: text) { _, _ in
                            if isFocused { isExpanded = true }
                        }
                        .onChange(of: isFocused) { _, focused in
                            if focused {
                                isExpanded = true
                            } else {
                                isExpanded = false
                                onEditingEnded?()
                            }
                        }
                        .onSubmit { closeSuggestions() }
                    if !text.isEmpty {
                        Button {
                            closeSuggestions()
                            text = ""
                            onEditingEnded?()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("清空\(title)", "Clear \(title)"))
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ShaveTheme.subtleSurface(scheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isFocused ? ShaveTheme.accent : ShaveTheme.cardBorder(scheme), lineWidth: isFocused ? 1.4 : 1)
                )

                Menu {
                    if let first = preferredIDs.first, let item = allItems.first(where: { $0.id == first }) {
                        Button(item.canonicalDisplayName) { select(item) }
                        Divider()
                    }
                    GearChoiceMenu(items: allItems, sort: $menuSort, onSelect: select)
                    Divider()
                    Button(L10n.t("新建\(title)…", "New \(title)…")) {
                        quickCreateError = nil
                        newItemName = text
                        newItemBrand = ""
                        showQuickCreateAlert = true
                    }
                } label: {
                    Image(systemName: "chevron.down.circle")
                        .font(.system(size: 16))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .accessibilityLabel(L10n.t("选择\(title)", "Select \(title)"))
                .frame(width: 28)
                .help(L10n.t("从器材库下拉选择", "Select from Gear Library"))
            }

            let suggestions = isExpanded && isFocused ? candidates : []
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions) { item in
                        Button {
                            select(item)
                        } label: {
                            HStack(spacing: 8) {
                                BrandAvatarView(brand: item.brand, size: 22, maxWidth: 30, category: category)
                                Text(L10n.brandDisplay(item.brand))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Text(item.model)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let gap = GearSpecFormatter.shortSpecTag(item.gapOrSpec) {
                                    TagPill(text: gap, neutral: true)
                                }
                                if let ks = item.knotSize, !ks.isEmpty {
                                    TagPill(text: ks, color: ShaveTheme.accent)
                                }
                                if let hb = item.handleBrand, !hb.isEmpty {
                                    TagPill(text: L10n.handleTag(hb), neutral: true)
                                }
                                if item.isSample {
                                    TagPill(text: L10n.t("小样", "Sample"), color: ShaveTheme.slate)
                                }
                                if !item.status.isDefaultNormal {
                                    TagPill(text: item.status.displayName, color: ShaveTheme.statusColor(for: item.status))
                                }
                                Spacer()
                                Text("\(item.count)")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if item.id != suggestions.last?.id {
                            Divider().padding(.leading, 11)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ShaveTheme.cardBackground(scheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(ShaveTheme.cardBorder(scheme), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
            }
        }
        .background {
            if isFocused && isExpanded {
                GearSuggestionEventMonitor(onDismiss: closeSuggestions)
            }
        }
        .sheet(isPresented: $showQuickCreateAlert) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.t("新建\(title)", "Add \(title)"))
                    .font(.headline)
                TextField(L10n.t("名称", "Name"), text: $newItemName)
                    .textFieldStyle(.roundedBorder)
                TextField(L10n.t("品牌（选填）", "Brand (Optional)"), text: $newItemBrand)
                    .textFieldStyle(.roundedBorder)
                if let err = quickCreateError {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(ShaveTheme.crimson)
                }
                HStack {
                    Spacer()
                    Button(L10n.t("取消", "Cancel")) {
                        quickCreateError = nil
                        showQuickCreateAlert = false
                    }
                    Button(L10n.t("添加", "Add")) {
                        quickCreateError = nil
                        let trimmed = newItemName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        switch store.createQuickGear(category: category, name: trimmed, brand: newItemBrand, bladeType: requiredBladeType) {
                        case .success(let ov):
                            text = ov.name
                            onEditingEnded?()
                            showQuickCreateAlert = false
                        case .failure(let error):
                            quickCreateError = error.localizedDescription
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ShaveTheme.accent)
                    .disabled(store.isReadOnlyProtected)
                }
            }
            .padding(22)
            .frame(width: 380)
        }
    }
}

private struct GearSuggestionEventMonitor: NSViewRepresentable {
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.onDismiss = onDismiss
        if view.monitor == nil {
            view.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak view] event in
                guard let view, let window = view.window, event.window === window else { return event }
                if event.type == .keyDown {
                    guard event.keyCode == 53 else { return event }
                    view.onDismiss?()
                    return nil
                }
                if !view.bounds.contains(view.convert(event.locationInWindow, from: nil)) { view.onDismiss?() }
                return event
            }
        }
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        if let monitor = view.monitor { NSEvent.removeMonitor(monitor) }
    }

    final class MonitorView: NSView {
        var onDismiss: (() -> Void)?
        var monitor: Any?
    }
}
