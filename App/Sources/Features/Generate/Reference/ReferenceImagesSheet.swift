import NovelCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// 参考图面板（B2：图生图 / 风格参考 Vibe / 精准参考 Precise Reference），统一采用 iOS 26 原生 `Form` 分组样式。
struct ReferenceImagesSheet: View {
    private enum ImporterKind {
        case vibe
        case preciseReference
    }

    private struct VibeMaskEditorPayload: Identifiable {
        let id = UUID()
        let itemID: UUID
        let sourceImageData: Data
        let maskState: InpaintMaskState?
        let maskData: Data?
        let cropToMask: Bool
    }

    @Bindable var model: GenerateModel
    var onRequestImg2Prompt: ((Data) -> Void)? = nil
    @State private var draft: ReferenceDraft
    @State private var singlePickerItem: PhotosPickerItem?
    @State private var vibePickerItems: [PhotosPickerItem] = []
    @State private var precisePickerItems: [PhotosPickerItem] = []
    @State private var isFileImporterPresented = false
    @State private var pendingImporterKind: ImporterKind = .vibe
    @State private var activeVibeMaskPayload: VibeMaskEditorPayload?
    @State private var imageLoadTask: Task<Void, Never>?
    @State private var loadErrorMessage: String?
    @State private var selectedDetent: PresentationDetent = .medium
    @FocusState private var focusedStrengthItemID: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    /// 精准参考生效时的目标模型（V5 Medium 自动映射为 V5 Full 通常模式）。
    private var preciseTargetModel: NovelImageModel {
        model.selectedModel == .v5FullMedium ? .v5Full : model.selectedModel
    }

    private var isV5PreciseModel: Bool {
        preciseTargetModel.isV5Family
    }

    private var preciseStrengthSliderMax: Double {
        preciseTargetModel.preciseReferenceStrengthSliderMax
    }

    private var modeBinding: Binding<ReferenceMode> {
        Binding(
            get: { draft.mode },
            set: { newMode in
                guard draft.mode != newMode else { return }
                focusedStrengthItemID = nil
                let carryOverImage: Data? =
                    switch draft.mode {
                    case .vibe:
                        draft.vibeItems.count == 1 ? draft.vibeItems.first?.sourceImageData : nil
                    case .character:
                        draft.preciseItems.count == 1 ? draft.preciseItems.first?.sourceImageData : nil
                    case .img2img:
                        draft.img2imgSourceData
                    }
                withAnimation(transitionAnimation) {
                    draft.mode = newMode
                    // 仅当目标模式为空且原模式为单图时做便捷顺带，不销毁已配置的图生图或精准参考
                    if let carryOverImage {
                        switch newMode {
                        case .vibe where draft.vibeItems.isEmpty && draft.preciseItems.isEmpty:
                            draft.vibeItems = [VibeSourceItem(sourceImageData: carryOverImage)]
                        case .character where draft.preciseItems.isEmpty && draft.vibeItems.isEmpty:
                            draft.preciseItems = [
                                PreciseReferenceItem(
                                    sourceImageData: carryOverImage,
                                    category: .characterAndStyle
                                )
                            ]
                        case .img2img where draft.img2imgSourceData == nil:
                            draft.img2imgSourceData = carryOverImage
                        default:
                            break
                        }
                    }
                }
            }
        )
    }

    private var availableModes: [ReferenceMode] {
        let modes = model.supportedReferenceModes
        return modes.isEmpty ? [.img2img] : modes
    }

    private var importerAllowedTypes: [UTType] {
        switch pendingImporterKind {
        case .vibe:
            NovelUTTypes.vibeImportTypes
        case .preciseReference:
            NovelUTTypes.preciseReferenceImportTypes
        }
    }

    init(
        model: GenerateModel,
        onRequestImg2Prompt: ((Data) -> Void)? = nil
    ) {
        self.model = model
        self.onRequestImg2Prompt = onRequestImg2Prompt
        var initial = model.referenceDraft
        let allowed = model.supportedReferenceModes
        if !allowed.isEmpty && !allowed.contains(initial.mode) {
            initial.mode = allowed[0]
        }
        _draft = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            Form {
                if availableModes.count > 1 {
                    Section {
                        Picker("参考模式", selection: modeBinding) {
                            ForEach(availableModes, id: \.self) { mode in
                                switch mode {
                                case .vibe:
                                    Text("风格参考").tag(ReferenceMode.vibe)
                                case .character:
                                    Text("精准参考").tag(ReferenceMode.character)
                                case .img2img:
                                    Text("图生图").tag(ReferenceMode.img2img)
                                }
                            }
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier(AccessibilityID.References.modePicker)
                    }
                }

                switch draft.mode {
                case .img2img:
                    img2imgSection
                case .vibe:
                    vibeSection
                case .character:
                    preciseReferenceSection
                }
            }
            .onChange(of: availableModes) { _, newModes in
                if let fallback = newModes.first, !newModes.contains(draft.mode) {
                    draft.mode = fallback
                }
            }
            .onChange(of: focusedStrengthItemID) { _, focused in
                if focused != nil && selectedDetent == .medium {
                    selectedDetent = .large
                }
            }
            .navigationTitle("参考图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: cancelEditing)
                        .accessibilityIdentifier(AccessibilityID.References.cancelButton)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: saveChanges)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier(AccessibilityID.References.doneButton)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        focusedStrengthItemID = nil
                    }
                }
            }
            .onChange(of: singlePickerItem) { _, newItem in
                guard let newItem else { return }
                imageLoadTask?.cancel()
                imageLoadTask = Task {
                    await loadSinglePickedImage(from: newItem)
                }
            }
            .onChange(of: vibePickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                imageLoadTask?.cancel()
                imageLoadTask = Task {
                    await loadVibePickedImages(from: newItems)
                }
            }
            .onChange(of: precisePickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                imageLoadTask?.cancel()
                imageLoadTask = Task {
                    await loadPrecisePickedImages(from: newItems)
                }
            }
            .onDisappear {
                imageLoadTask?.cancel()
                imageLoadTask = nil
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: importerAllowedTypes
            ) { result in
                switch pendingImporterKind {
                case .vibe:
                    handleVibeFileImportResult(result)
                case .preciseReference:
                    handlePreciseArchiveImportResult(result)
                }
            }
            .alert(
                "读取失败",
                isPresented: Binding(
                    get: { loadErrorMessage != nil },
                    set: { isPresented in
                        if !isPresented { loadErrorMessage = nil }
                    }
                )
            ) {
                Button("好", role: .cancel) {
                    loadErrorMessage = nil
                }
            } message: {
                if let loadErrorMessage {
                    Text(loadErrorMessage)
                }
            }
            .fullScreenCover(item: $activeVibeMaskPayload) { payload in
                VibeMaskEditorView(
                    sourceImageData: payload.sourceImageData,
                    initialMaskState: payload.maskState,
                    initialMaskData: payload.maskData,
                    initialCropToMask: payload.cropToMask
                ) { renderedMask, updatedMaskState, cropToMask in
                    if let idx = draft.vibeItems.firstIndex(where: { $0.id == payload.itemID }) {
                        draft.vibeItems[idx].maskData = renderedMask
                        draft.vibeItems[idx].maskState = renderedMask != nil ? updatedMaskState : nil
                        draft.vibeItems[idx].cropToMask = cropToMask
                    }
                }
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var img2imgSection: some View {
        if let sourceData = draft.img2imgSourceData {
            Section {
                FormAttachmentHeaderRow(title: String(localized: "源图")) {
                    DataImageView(
                        data: sourceData,
                        contentMode: .fill,
                        maxPixelSize: GalleryImagePipeline.ThumbnailTier.compact.pixelSize
                    )
                } trailing: {
                    FormAttachmentRemoveButton(
                        accessibilityLabel: "移除源图",
                        action: removeImg2ImgSource
                    )
                }

                FormSliderRow(title: "重绘强度", value: $draft.img2imgStrength, range: 0...1, step: 0.05)
                FormSliderRow(title: "附加噪声", value: $draft.img2imgNoise, range: 0...1, step: 0.05)
                Toggle("色彩校正", isOn: $draft.img2imgColorCorrect)

                if onRequestImg2Prompt != nil {
                    Button {
                        triggerImg2Prompt(for: sourceData)
                    } label: {
                        Label("看图反推…", systemImage: AppSymbols.img2Prompt)
                    }
                }
            }
        } else {
            Section {
                PhotosPicker(selection: $singlePickerItem, matching: .images) {
                    Label("添加图片", systemImage: AppSymbols.add)
                }
            }
        }
    }

    @ViewBuilder
    private var vibeSection: some View {
        if draft.vibeItems.count >= 2 {
            Section {
                Toggle("自动归一化强度", isOn: $draft.normalizeVibeStrength)
                    .accessibilityIdentifier(AccessibilityID.References.normalizeStrengthToggle)
            }
        }

        ForEach(draft.vibeItems.enumerated(), id: \.element.id) { index, item in
            vibeItemSection(index: index, itemID: item.id)
        }

        let hasExportableVibes = draft.vibeItems.contains(where: \.hasPreencodedVector)
        let remainingVibes = max(0, VibeReference.maxCount - draft.vibeItems.count)
        if remainingVibes > 0 || hasExportableVibes {
            Section {
                if remainingVibes > 0 {
                    PhotosPicker(
                        selection: $vibePickerItems,
                        maxSelectionCount: remainingVibes,
                        matching: .images
                    ) {
                        HStack {
                            Label("添加图片", systemImage: AppSymbols.add)
                            Spacer()
                            FormAttachmentCountLabel(
                                current: draft.vibeItems.count,
                                maximum: VibeReference.maxCount
                            )
                        }
                    }

                    Button {
                        pendingImporterKind = .vibe
                        isFileImporterPresented = true
                    } label: {
                        Label("导入 Vibe 文件", systemImage: AppSymbols.folder)
                    }
                    .accessibilityIdentifier(AccessibilityID.References.importVibeFileButton)
                }

                if hasExportableVibes {
                    ShareLink(
                        item: VibeDocumentShareItem(manualItems: draft.vibeItems),
                        preview: SharePreview("Vibe")
                    ) {
                        Label("导出 Vibe 文件", systemImage: AppSymbols.share)
                    }
                    .accessibilityIdentifier(AccessibilityID.References.exportVibeFileButton)
                }
            }
        }
    }

    @ViewBuilder
    private func vibeItemSection(index: Int, itemID: UUID) -> some View {
        if let itemIndex = draft.vibeItems.firstIndex(where: { $0.id == itemID }) {
            let item = draft.vibeItems[itemIndex]
            Section {
                FormAttachmentHeaderRow(
                    title: item.displayName ?? String(localized: "参考图 \((index + 1).formatted())"),
                    showsPreencodedBadge: item.hasPreencodedVector
                ) {
                    if let previewData = item.previewImageData {
                        DataImageView(
                            data: previewData,
                            contentMode: .fill,
                            maxPixelSize: GalleryImagePipeline.ThumbnailTier.compact.pixelSize
                        )
                    } else {
                        Rectangle()
                            .fill(Color(.tertiarySystemFill))
                            .overlay {
                                Image(systemName: AppSymbols.stylePreset)
                                    .foregroundStyle(.secondary)
                            }
                    }
                } trailing: {
                    FormAttachmentRemoveButton(accessibilityLabel: "移除参考图") {
                        removeVibeItem(id: itemID)
                    }
                }

                FormSliderRow(
                    title: "参考强度",
                    value: vibeItemBinding(id: itemID, keyPath: \.strength, default: item.strength),
                    range: 0...1,
                    step: 0.05
                )
                FormSliderRow(
                    title: "信息提取",
                    value: vibeItemBinding(
                        id: itemID,
                        keyPath: \.informationExtracted,
                        default: item.informationExtracted
                    ),
                    range: 0...1,
                    step: 0.05,
                    isDisabled: item.isEncodingOnly
                )

                if let sourceData = item.sourceImageData, !sourceData.isEmpty {
                    HStack {
                        Button {
                            activeVibeMaskPayload = VibeMaskEditorPayload(
                                itemID: itemID,
                                sourceImageData: sourceData,
                                maskState: item.maskState,
                                maskData: item.maskData,
                                cropToMask: item.cropToMask
                            )
                        } label: {
                            Label(
                                item.hasMask ? "编辑区域遮罩" : "区域遮罩",
                                systemImage: AppSymbols.vibeMask
                            )
                        }
                        Spacer()
                        if item.hasMask {
                            Button("清除遮罩", systemImage: AppSymbols.clearCircle) {
                                if let liveIndex = draft.vibeItems.firstIndex(where: { $0.id == itemID }) {
                                    draft.vibeItems[liveIndex].maskData = nil
                                    draft.vibeItems[liveIndex].maskState = nil
                                }
                            }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                            .buttonStyle(.borderless)
                        }
                    }

                    if item.hasMask {
                        Toggle(
                            "裁剪至遮罩区域",
                            isOn: vibeItemBinding(id: itemID, keyPath: \.cropToMask, default: item.cropToMask)
                        )
                    }
                }

                if onRequestImg2Prompt != nil, let analysisData = item.analysisImageData {
                    Button {
                        triggerImg2Prompt(for: analysisData)
                    } label: {
                        Label("看图反推…", systemImage: AppSymbols.img2Prompt)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var preciseReferenceSection: some View {
        ForEach(draft.preciseItems.enumerated(), id: \.element.id) { index, item in
            preciseItemSection(index: index, itemID: item.id)
        }

        let remainingCount = max(0, DirectorReference.maxCount - draft.preciseItems.count)
        let exportEntries = draft.preciseItems.enumerated().map { idx, item in
            item.toDocumentEntry(for: preciseTargetModel, index: idx)
        }

        if remainingCount > 0 || !exportEntries.isEmpty {
            Section {
                if remainingCount > 0 {
                    PhotosPicker(
                        selection: $precisePickerItems,
                        maxSelectionCount: remainingCount,
                        matching: .images
                    ) {
                        HStack {
                            Label("添加图片", systemImage: AppSymbols.add)
                            Spacer()
                            FormAttachmentCountLabel(
                                current: draft.preciseItems.count,
                                maximum: DirectorReference.maxCount
                            )
                        }
                    }

                    Button {
                        pendingImporterKind = .preciseReference
                        isFileImporterPresented = true
                    } label: {
                        Label("导入参考包", systemImage: AppSymbols.folder)
                    }
                    .accessibilityIdentifier(AccessibilityID.References.importPreciseBundleButton)
                }

                if !exportEntries.isEmpty {
                    ShareLink(
                        item: PreciseReferenceDocumentShareItem(entries: exportEntries),
                        preview: SharePreview(PreciseReferenceDocument.defaultArchiveFilename)
                    ) {
                        Label("导出参考包", systemImage: AppSymbols.share)
                    }
                    .accessibilityIdentifier(AccessibilityID.References.exportPreciseBundleButton)
                }
            }
        }
    }

    @ViewBuilder
    private func preciseItemSection(index: Int, itemID: UUID) -> some View {
        if let itemIndex = draft.preciseItems.firstIndex(where: { $0.id == itemID }) {
            let item = draft.preciseItems[itemIndex]
            let availableCategories = availablePreciseCategories(for: item)
            let isIncompatibleOnCurrentModel =
                !isV5PreciseModel && item.category == .costume

            Section {
                FormAttachmentHeaderRow(
                    title: item.filename ?? String(localized: "参考图 \((index + 1).formatted())"),
                    isDimmed: !item.isEnabled || isIncompatibleOnCurrentModel
                ) {
                    DataImageView(
                        data: item.sourceImageData,
                        contentMode: .fill,
                        maxPixelSize: GalleryImagePipeline.ThumbnailTier.compact.pixelSize
                    )
                } trailing: {
                    FormAttachmentRemoveButton(accessibilityLabel: "移除参考图") {
                        removePreciseItem(id: itemID)
                    }
                }

                Toggle(
                    "启用参考图",
                    isOn: Binding(
                        get: { draft.preciseItems.first(where: { $0.id == itemID })?.isEnabled ?? item.isEnabled },
                        set: { newValue in setPreciseItemEnabled(id: itemID, isEnabled: newValue) }
                    )
                )

                Picker(
                    "类型",
                    selection: Binding(
                        get: {
                            draft.preciseItems.first(where: { $0.id == itemID })?.category ?? item.category
                        },
                        set: { newCategory in
                            guard let liveIndex = draft.preciseItems.firstIndex(where: { $0.id == itemID }) else {
                                return
                            }
                            draft.preciseItems[liveIndex].category = newCategory
                            draft.preciseItems[liveIndex].prefersSameOutfit = newCategory.defaultPrefersSameOutfit
                        }
                    )
                ) {
                    ForEach(availableCategories, id: \.self) { category in
                        Text(NovelParameterLabels.preciseReferenceCategoryTitle(category))
                            .tag(category)
                    }
                }
                .disabled(!item.isEnabled)

                if isV5PreciseModel && item.category.supportsOutfitPreference {
                    Toggle(
                        "保持原服装",
                        isOn: preciseItemBinding(
                            id: itemID,
                            keyPath: \.prefersSameOutfit,
                            default: item.prefersSameOutfit
                        )
                    )
                    .disabled(!item.isEnabled)
                }

                preciseStrengthRow(itemID: itemID, fallbackStrength: item.strength, isDisabled: !item.isEnabled)

                if !isV5PreciseModel {
                    FormSliderRow(
                        title: "保真度",
                        value: preciseItemBinding(id: itemID, keyPath: \.fidelity, default: item.fidelity),
                        range: 0...1,
                        step: 0.05,
                        isDisabled: !item.isEnabled
                    )
                }

                if onRequestImg2Prompt != nil {
                    Button {
                        triggerImg2Prompt(for: item.sourceImageData)
                    } label: {
                        Label("看图反推…", systemImage: AppSymbols.img2Prompt)
                    }
                }
            }
        }
    }

    private func availablePreciseCategories(
        for item: PreciseReferenceItem
    ) -> [DirectorReference.BaseCategory] {
        var list = DirectorReference.BaseCategory.availableCategories(for: preciseTargetModel)
        if !list.contains(item.category) {
            list.append(item.category)
        }
        return list
    }

    private func vibeItemBinding<Value>(
        id: UUID,
        keyPath: WritableKeyPath<VibeSourceItem, Value>,
        default fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { draft.vibeItems.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard let liveIndex = draft.vibeItems.firstIndex(where: { $0.id == id }) else { return }
                draft.vibeItems[liveIndex][keyPath: keyPath] = newValue
            }
        )
    }

    private func preciseItemBinding<Value>(
        id: UUID,
        keyPath: WritableKeyPath<PreciseReferenceItem, Value>,
        default fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { draft.preciseItems.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard let liveIndex = draft.preciseItems.firstIndex(where: { $0.id == id }) else { return }
                draft.preciseItems[liveIndex][keyPath: keyPath] = newValue
            }
        )
    }

    private func preciseStrengthRow(
        itemID: UUID,
        fallbackStrength: Double,
        isDisabled: Bool
    ) -> some View {
        let currentStrength = draft.preciseItems.first(where: { $0.id == itemID })?.strength ?? fallbackStrength
        let sliderBinding = Binding<Double>(
            get: {
                let raw = draft.preciseItems.first(where: { $0.id == itemID })?.strength ?? fallbackStrength
                return min(max(raw, 0.0), preciseStrengthSliderMax)
            },
            set: { newValue in
                guard let liveIndex = draft.preciseItems.firstIndex(where: { $0.id == itemID }) else { return }
                draft.preciseItems[liveIndex].strength = newValue
            }
        )
        let directValueBinding = Binding<Double>(
            get: { draft.preciseItems.first(where: { $0.id == itemID })?.strength ?? fallbackStrength },
            set: { newValue in
                guard newValue.isFinite,
                    let liveIndex = draft.preciseItems.firstIndex(where: { $0.id == itemID })
                else {
                    return
                }
                draft.preciseItems[liveIndex].strength = min(max(newValue, -5.0), 5.0)
            }
        )

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("参考强度")
                Spacer()
                TextField(
                    "1.00",
                    value: directValueBinding,
                    format: .number.precision(.fractionLength(2))
                )
                .keyboardType(.numbersAndPunctuation)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .foregroundStyle(currentStrength < 0 ? Color.orange : Color.secondary)
                .focused($focusedStrengthItemID, equals: itemID)
                .frame(width: 64)
            }
            Slider(value: sliderBinding, in: 0.0...preciseStrengthSliderMax, step: 0.05)
                .accessibilityLabel("参考强度")
                .disabled(isDisabled)
        }
        .opacity(isDisabled ? 0.6 : 1.0)
    }

    private func handleVibeFileImportResult(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            imageLoadTask?.cancel()
            imageLoadTask = Task {
                do throws(RecipeAndVibeImportLoader.ImportError) {
                    let loaded = try await RecipeAndVibeImportLoader.loadVibeFiles(fromSecurityScopedURL: url)
                    guard !Task.isCancelled else { return }
                    let remaining = max(0, VibeReference.maxCount - draft.vibeItems.count)
                    guard remaining > 0 else { return }
                    let newItems = loaded.files.prefix(remaining).map {
                        VibeSourceItem.fromVibeTransferFile($0)
                    }
                    withAnimation(transitionAnimation) {
                        draft.preciseItems = []
                        draft.vibeItems.append(contentsOf: newItems)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    loadErrorMessage = RecipeAndVibeImportLoader.userFacingMessage(for: error)
                }
            }
        case .failure:
            loadErrorMessage = String(localized: "无法打开所选文件")
        }
    }

    private func handlePreciseArchiveImportResult(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            imageLoadTask?.cancel()
            imageLoadTask = Task {
                do throws(PreciseReferenceDocumentError) {
                    let document = try await RecipeAndVibeImportLoader.loadPreciseReferenceDocument(
                        fromSecurityScopedURL: url
                    )
                    guard !Task.isCancelled else { return }
                    let remaining = max(0, DirectorReference.maxCount - draft.preciseItems.count)
                    guard remaining > 0 else {
                        loadErrorMessage = String(localized: "精准参考图已达 16 张上限")
                        return
                    }
                    let imported = document.entries.prefix(remaining).map(PreciseReferenceItem.fromDocumentEntry)
                    withAnimation(transitionAnimation) {
                        draft.vibeItems = []
                        draft.preciseItems.append(contentsOf: imported)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    loadErrorMessage = String(localized: "无效的官方参考包（reference_images.zip）")
                }
            }
        case .failure:
            loadErrorMessage = String(localized: "无法打开所选文件")
        }
    }

    private func loadSinglePickedImage(from item: PhotosPickerItem) async {
        defer { singlePickerItem = nil }
        guard let rawData = try? await item.loadTransferable(type: Data.self),
            !rawData.isEmpty,
            let data = await ReferenceImageNormalizer.normalizePickedImageData(rawData)
        else {
            if !Task.isCancelled {
                loadErrorMessage = String(localized: "无法读取或转换所选图片，请换一张重试")
            }
            return
        }
        guard !Task.isCancelled else { return }
        withAnimation(transitionAnimation) {
            switch draft.mode {
            case .img2img:
                draft.img2imgSourceData = data
                draft.img2imgMaskData = nil
            case .character:
                draft.vibeItems = []
                if draft.preciseItems.count < DirectorReference.maxCount {
                    draft.preciseItems.append(
                        PreciseReferenceItem(sourceImageData: data, category: .characterAndStyle)
                    )
                }
            case .vibe:
                draft.preciseItems = []
                draft.vibeItems.append(VibeSourceItem(sourceImageData: data))
            }
        }
    }

    private func loadVibePickedImages(from items: [PhotosPickerItem]) async {
        defer { vibePickerItems.removeAll() }
        var failedCount = 0
        for item in items {
            guard !Task.isCancelled, draft.vibeItems.count < VibeReference.maxCount else { break }
            if let rawData = try? await item.loadTransferable(type: Data.self),
                !rawData.isEmpty,
                let data = await ReferenceImageNormalizer.normalizePickedImageData(rawData)
            {
                guard !Task.isCancelled else { return }
                withAnimation(transitionAnimation) {
                    draft.preciseItems = []
                    draft.vibeItems.append(VibeSourceItem(sourceImageData: data))
                }
            } else {
                failedCount += 1
            }
        }
        if !Task.isCancelled && failedCount > 0 {
            loadErrorMessage = String(localized: "部分图片无法读取或转换，已自动跳过")
        }
    }

    private func loadPrecisePickedImages(from items: [PhotosPickerItem]) async {
        defer { precisePickerItems.removeAll() }
        var failedCount = 0
        for item in items {
            guard !Task.isCancelled, draft.preciseItems.count < DirectorReference.maxCount else { break }
            if let rawData = try? await item.loadTransferable(type: Data.self),
                !rawData.isEmpty,
                let data = await ReferenceImageNormalizer.normalizePickedImageData(rawData)
            {
                guard !Task.isCancelled else { return }
                withAnimation(transitionAnimation) {
                    draft.vibeItems = []
                    draft.preciseItems.append(
                        PreciseReferenceItem(sourceImageData: data, category: .characterAndStyle)
                    )
                }
            } else {
                failedCount += 1
            }
        }
        if !Task.isCancelled && failedCount > 0 {
            loadErrorMessage = String(localized: "部分图片无法读取或转换，已自动跳过")
        }
    }

    private func removeImg2ImgSource() {
        withAnimation(transitionAnimation) {
            draft.img2imgSourceData = nil
            draft.img2imgMaskData = nil
        }
    }

    private func removeVibeItem(id itemID: UUID) {
        withAnimation(transitionAnimation) {
            draft.vibeItems.removeAll { $0.id == itemID }
        }
    }

    private func setPreciseItemEnabled(id itemID: UUID, isEnabled: Bool) {
        guard let idx = draft.preciseItems.firstIndex(where: { $0.id == itemID }),
            draft.preciseItems[idx].isEnabled != isEnabled
        else { return }
        withAnimation(transitionAnimation) {
            draft.preciseItems[idx].isEnabled = isEnabled
        }
    }

    private func removePreciseItem(id itemID: UUID) {
        if focusedStrengthItemID == itemID {
            focusedStrengthItemID = nil
        }
        withAnimation(transitionAnimation) {
            draft.preciseItems.removeAll { $0.id == itemID }
        }
    }

    private func cancelEditing() {
        focusedStrengthItemID = nil
        dismiss()
    }

    private func saveChanges() {
        focusedStrengthItemID = nil
        model.applyReferenceDraft(draft)
        dismiss()
    }

    private func triggerImg2Prompt(for data: Data) {
        focusedStrengthItemID = nil
        model.applyReferenceDraft(draft)
        onRequestImg2Prompt?(data)
        dismiss()
    }
}

#if DEBUG
    #Preview {
        ReferenceImagesSheet(model: GenerateModel.preview())
    }
#endif
