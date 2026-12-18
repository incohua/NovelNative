import NovelCore
import PhotosUI
import SwiftUI

/// 新建或编辑统一画风配方（支持独立示例图、共享双视图正/负向提示词编辑器、图库挑词胶囊与最多 16 张 Vibe 风格参考图）。
struct StylePresetEditorSheet: View {
    let imageFiles: any GalleryImageFileStore
    let recipeImageFiles: any GalleryImageFileStore
    let tagCatalog: any TagCatalogQuerying
    let llmSettings: LLMSettingsModel?
    let customPromptPresets: [AIPromptPreset]
    let recentCustomInstructions: [String]
    let onClearRecentCustomInstructions: (() -> Void)?
    let onOpenLLMSettings: (() -> Void)?
    let onOpenAIPromptSettings: (() -> Void)?
    let onSave: (StylePresetDraft) -> Void

    @State private var model: StylePresetEditorModel
    @State private var coverPickerItem: PhotosPickerItem?
    @State private var vibePickerItems: [PhotosPickerItem] = []
    @State private var img2PromptPickerItem: PhotosPickerItem?
    @FocusState private var isNameFocused: Bool
    @State private var positiveFocus: PromptEditorField?
    @State private var negativeFocus: PromptEditorField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    init(
        draft: StylePresetDraft,
        imageFiles: any GalleryImageFileStore,
        recipeImageFiles: any GalleryImageFileStore,
        tagCatalog: any TagCatalogQuerying,
        llmSettings: LLMSettingsModel? = nil,
        isMagicPromptConfigured: Bool = false,
        customPromptPresets: [AIPromptPreset] = [],
        recentCustomInstructions: [String] = [],
        onRunMagicPrompt: ((String, AIPromptExecutionRequest) async throws -> String)? = nil,
        onRunNegativeMagicPrompt: ((String, AIPromptExecutionRequest) async throws -> String)? = nil,
        onRecordCustomInstruction: ((String) -> Void)? = nil,
        onClearRecentCustomInstructions: (() -> Void)? = nil,
        onOpenLLMSettings: (() -> Void)? = nil,
        onOpenAIPromptSettings: (() -> Void)? = nil,
        onSave: @escaping (StylePresetDraft) -> Void
    ) {
        self.imageFiles = imageFiles
        self.recipeImageFiles = recipeImageFiles
        self.tagCatalog = tagCatalog
        self.llmSettings = llmSettings
        self.customPromptPresets = customPromptPresets
        self.recentCustomInstructions = recentCustomInstructions
        self.onClearRecentCustomInstructions = onClearRecentCustomInstructions
        self.onOpenLLMSettings = onOpenLLMSettings
        self.onOpenAIPromptSettings = onOpenAIPromptSettings
        self.onSave = onSave
        _model = State(
            initialValue: StylePresetEditorModel(
                draft: draft,
                tagCatalog: tagCatalog,
                isMagicPromptConfigured: isMagicPromptConfigured,
                onRunMagicPrompt: onRunMagicPrompt,
                onRunNegativeMagicPrompt: onRunNegativeMagicPrompt,
                onRecordCustomInstruction: onRecordCustomInstruction
            )
        )
    }

    init(
        draft: StylePresetDraft,
        context: StylePresetEditorContext,
        onOpenLLMSettings: (() -> Void)? = nil,
        onOpenAIPromptSettings: (() -> Void)? = nil,
        onSave: @escaping (StylePresetDraft) -> Void
    ) {
        let llm = context.llmSettings
        self.init(
            draft: draft,
            imageFiles: context.imageFiles,
            recipeImageFiles: context.recipeImageFiles,
            tagCatalog: context.tagCatalog,
            llmSettings: llm,
            isMagicPromptConfigured: llm.hasConfiguredActiveLLM,
            customPromptPresets: llm.textTransformPresets,
            recentCustomInstructions: llm.recentCustomInstructions,
            onRunMagicPrompt: { prompt, request in
                try await llm.transformPrompt(prompt, request: request, isNegative: false)
            },
            onRunNegativeMagicPrompt: { prompt, request in
                try await llm.transformPrompt(prompt, request: request, isNegative: true)
            },
            onRecordCustomInstruction: llm.recordRecentCustomInstruction,
            onClearRecentCustomInstructions: llm.clearRecentCustomInstructions,
            onOpenLLMSettings: onOpenLLMSettings,
            onOpenAIPromptSettings: onOpenAIPromptSettings,
            onSave: onSave
        )
    }

    private var effectiveCustomPromptPresets: [AIPromptPreset] {
        llmSettings?.textTransformPresets ?? customPromptPresets
    }

    private var effectiveRecentCustomInstructions: [String] {
        llmSettings?.recentCustomInstructions ?? recentCustomInstructions
    }

    private var suggestionVisibilityAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    private var inlineBadgeTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity)
    }

    var body: some View {
        NavigationStack {
            observedEditorForm
                .alert("未配置 AI 模型", isPresented: $model.isMagicUnconfiguredAlertPresented) {
                    if let onOpenLLMSettings {
                        Button("前往设置") {
                            clearAllFocusAndDismiss()
                            onOpenLLMSettings()
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("请先在设置中配置 OpenAI 兼容 AI 模型与 API Key。")
                }
                .alert(
                    model.alertTitle,
                    isPresented: Binding(
                        get: { model.alertMessage != nil },
                        set: { isPresented in
                            if !isPresented { model.alertMessage = nil }
                        }
                    )
                ) {
                    Button("好", role: .cancel) {
                        model.alertMessage = nil
                    }
                } message: {
                    if let alertMessage = model.alertMessage {
                        Text(alertMessage)
                    }
                }
                .fileImporter(
                    isPresented: $model.isVibeFileImporterPresented,
                    allowedContentTypes: NovelUTTypes.vibeImportTypes
                ) { result in
                    model.handleVibeFileImportResult(result, animation: transitionAnimation)
                }
                .photosPicker(
                    isPresented: $model.isImg2PromptPhotoPickerPresented,
                    selection: $img2PromptPickerItem,
                    matching: .images
                )
                .onChange(of: img2PromptPickerItem) { _, newItem in
                    guard let newItem else { return }
                    img2PromptPickerItem = nil
                    model.loadImg2PromptPickedImage(from: newItem)
                }
                .sheet(
                    item: $model.activeEditorSheet,
                    onDismiss: handlePostChildSheetDismiss
                ) { sheet in
                    switch sheet {
                    case .customInstruction(let segment):
                        CustomAIInstructionSheet(
                            recentInstructions: effectiveRecentCustomInstructions,
                            onClearRecent: onClearRecentCustomInstructions
                        ) { instruction in
                            runMagic(.customInstruction(instruction), for: segment)
                        }
                    case .img2Prompt(let context):
                        if let llmSettings {
                            Img2PromptSheet(
                                context: context,
                                llm: llmSettings,
                                tagCatalog: tagCatalog,
                                onSelectOutcome: { outcome in
                                    model.pendingImg2PromptOutcome = outcome
                                }
                            )
                        }
                    }
                }
        }
        .presentationSizing(.form)
        .presentationDetents([.large])
    }

    private var baseEditorForm: some View {
        Form {
            identitySection
            sourceTagsSection
            positivePromptSection
            negativePromptSection
            vibeReferencesSection
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(model.draft.isEditingExisting ? "编辑配方" : "新建配方")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PromptSuggestionFloatingBar(
                suggestions: model.displayedSuggestions,
                onSelect: { item in
                    model.applySuggestion(
                        item,
                        positiveFocus: positiveFocus,
                        negativeFocus: negativeFocus,
                        animation: suggestionVisibilityAnimation
                    )
                },
                isExpanded: $model.isSuggestionStripExpanded,
                maxExpandedHeight: 184,
                maxWidth: nil,
                isVisible: model.isSuggestionStripVisible
            )
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消", action: closeSheet)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: savePreset)
                    .disabled(!model.draft.canSave || model.isRunningMagicPrompt)
            }
        }
    }

    private var promptObservedForm: some View {
        baseEditorForm
            .onChange(of: model.positiveEditorMode) { _, _ in
                model.commitPositiveTagDraft()
                scheduleSuggestions()
            }
            .onChange(of: model.negativeEditorMode) { _, _ in
                model.commitNegativeTagDraft()
                scheduleSuggestions()
            }
            .onChange(of: isNameFocused) { _, focused in
                if focused {
                    positiveFocus = nil
                    negativeFocus = nil
                }
            }
            .onChange(of: positiveFocus) { _, newValue in
                if newValue != nil {
                    negativeFocus = nil
                    isNameFocused = false
                }
                handleFocusOrTextChange()
            }
            .onChange(of: negativeFocus) { _, newValue in
                if newValue != nil {
                    positiveFocus = nil
                    isNameFocused = false
                }
                handleFocusOrTextChange()
            }
            .onChange(of: model.draft.positivePrompt) { oldValue, newValue in
                model.handlePromptChanged(segment: .positive, oldValue: oldValue, newValue: newValue)
                scheduleSuggestions()
            }
            .onChange(of: model.positiveTagDraft) { _, _ in
                scheduleSuggestions()
            }
            .onChange(of: model.draft.negativePrompt) { oldValue, newValue in
                model.handlePromptChanged(segment: .negative, oldValue: oldValue, newValue: newValue)
                scheduleSuggestions()
            }
            .onChange(of: model.negativeTagDraft) { _, _ in
                scheduleSuggestions()
            }
    }

    private var observedEditorForm: some View {
        promptObservedForm
            .task {
                await model.loadSourceTagTranslations()
            }
            .onChange(of: coverPickerItem) { _, newItem in
                guard let newItem else { return }
                model.startLoadingPickedCoverImage(from: newItem, animation: transitionAnimation) {
                    coverPickerItem = nil
                }
            }
            .onChange(of: vibePickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                model.startLoadingPickedVibeImages(from: newItems, animation: transitionAnimation) {
                    vibePickerItems.removeAll()
                }
            }
            .onDisappear {
                model.cancelAllTasks()
            }
    }

    private var identitySection: some View {
        Section {
            TextField("配方名称", text: $model.draft.name)
                .focused($isNameFocused)

            HStack(spacing: 12) {
                coverPreviewThumbnail
                    .frame(width: 52, height: 68)
                    .clipShape(.rect(cornerRadius: 10))

                Text("示例图")
                    .font(.body)

                Spacer()

                let hasExplicitCover = model.draft.hasExplicitCoverImage
                PhotosPicker(selection: $coverPickerItem, matching: .images) {
                    Text(hasExplicitCover ? "更换" : "添加")
                        .font(.subheadline.weight(.medium))
                }

                if hasExplicitCover {
                    FormAttachmentRemoveButton(accessibilityLabel: "移除示例图") {
                        withAnimation(transitionAnimation) {
                            model.draft.clearCoverImage()
                        }
                    }
                    .geometryGroup()
                    .transition(inlineBadgeTransition)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var coverPreviewThumbnail: some View {
        if let data = model.draft.coverImageData, !data.isEmpty {
            DataImageView(
                data: data,
                contentMode: .fill,
                maxPixelSize: GalleryImagePipeline.ThumbnailTier.compact.pixelSize
            )
        } else if let coverFileName = model.draft.coverImageFileName, !coverFileName.isEmpty {
            GalleryThumbnailView(
                fileName: coverFileName,
                imageFiles: recipeImageFiles,
                maxPixelSize: GalleryImagePipeline.ThumbnailTier.compact.pixelSize
            )
        } else if let thumbnailFileName = model.draft.thumbnailFileName, !thumbnailFileName.isEmpty {
            GalleryThumbnailView(
                fileName: thumbnailFileName,
                imageFiles: imageFiles,
                maxPixelSize: GalleryImagePipeline.ThumbnailTier.compact.pixelSize
            )
        } else {
            Rectangle()
                .fill(Color(.tertiarySystemFill))
                .overlay {
                    Image(systemName: AppSymbols.photo)
                        .foregroundStyle(.secondary)
                }
        }
    }

    @ViewBuilder
    private var sourceTagsSection: some View {
        if !model.draft.sourceTags.isEmpty {
            Section {
                FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(model.draft.sourceTags, id: \.self) { tag in
                        tagSelectionChip(tag)
                    }
                }
                .padding(.vertical, 4)

                HStack(spacing: 14) {
                    Button("全选") {
                        withAnimation(transitionAnimation) {
                            model.draft.selectAllSourceTags()
                        }
                    }
                    .font(.footnote.weight(.medium))

                    Button("仅画风") {
                        withAnimation(transitionAnimation) {
                            model.draft.selectHeuristicStyleTags()
                        }
                    }
                    .font(.footnote.weight(.medium))

                    Spacer()

                    if !model.draft.selectedSourceTags.isEmpty {
                        Button("清空") {
                            withAnimation(transitionAnimation) {
                                model.draft.clearSelectedSourceTags()
                            }
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .geometryGroup()
                        .transition(inlineBadgeTransition)
                    }
                }
            } header: {
                Text("点选要保留的标签（已选 \(model.draft.selectedSourceTags.count.formatted())）")
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
            }
        }
    }

    private var positivePromptSection: some View {
        let magicHandler: ((AIPromptExecutionRequest) -> Void)? =
            model.canRunPositiveMagic ? { request in runMagic(request, for: .positive) } : nil
        let customInstructionHandler: (() -> Void)? =
            model.canRunPositiveMagic ? { presentCustomInstruction(for: .positive) } : nil
        let img2PromptHandler: (() -> Void)? =
            llmSettings != nil ? { requestImg2PromptFromPhotoPicker() } : nil
        let manageAIPromptsHandler: (() -> Void)? =
            onOpenAIPromptSettings != nil ? { openAIPromptSettings() } : nil

        return Section("画风提示词") {
            SharedPromptEditorView(
                text: $model.draft.positivePrompt,
                mode: $model.positiveEditorMode,
                tagDraft: $model.positiveTagDraft,
                focus: $positiveFocus,
                placeholder: String(localized: "画师串 / 画风提示词"),
                weightStyle: .numeric(allowsNegative: true),
                tagCatalog: tagCatalog,
                showsInlineModeToggle: true,
                isEmbeddedInForm: true,
                showsToolbarOnlyWhenFocused: true,
                embeddedMinHeight: 96,
                embeddedLineLimit: 3...8,
                isMagicRunning: model.magicState.isRunning(for: .positive),
                canUndoMagic: model.magicState.canUndo(for: .positive),
                magicPreviousText: model.magicState.previousText(for: .positive),
                magicSuccessCount: model.positiveMagicSuccessCount,
                magicErrorCount: model.positiveMagicErrorCount,
                customPromptPresets: effectiveCustomPromptPresets,
                onRunMagic: magicHandler,
                onRequestCustomInstruction: customInstructionHandler,
                onRequestImg2Prompt: img2PromptHandler,
                onManageAIPrompts: manageAIPromptsHandler,
                onCancelMagic: model.cancelMagicPrompt,
                onUndoMagic: model.undoMagicPrompt,
                onCommitTagDraft: {
                    model.commitPositiveTagDraft()
                    scheduleSuggestions()
                },
                onAdjustWeight: { model.adjustWeight(for: .positive, strengthen: $0, selection: $1) },
                onUpdateTag: { model.updateTag(for: .positive, at: $0, newText: $1) },
                onAdjustTagWeight: { model.adjustTagWeight(for: .positive, at: $0, step: $1) },
                onResetTagWeight: { model.resetTagWeight(for: .positive, at: $0) },
                onToggleTagDisabled: { model.toggleTagDisabled(for: .positive, at: $0) },
                onRemoveTag: { model.removeTag(for: .positive, at: $0) },
                onMoveTag: { model.moveTag(for: .positive, from: $0, to: $1) },
                onFormat: { model.formatPrompt(for: .positive) },
                onClear: { model.clearPrompt(for: .positive, animation: suggestionVisibilityAnimation) },
                leadingActions: { EmptyView() },
                trailingActions: { keyboardDismissButton(for: .positive) }
            )
            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        }
    }

    private var negativePromptSection: some View {
        let magicHandler: ((AIPromptExecutionRequest) -> Void)? =
            model.canRunNegativeMagic ? { request in runMagic(request, for: .negative) } : nil
        let customInstructionHandler: (() -> Void)? =
            model.canRunNegativeMagic ? { presentCustomInstruction(for: .negative) } : nil
        let manageAIPromptsHandler: (() -> Void)? =
            onOpenAIPromptSettings != nil ? { openAIPromptSettings() } : nil

        return Section("配套负向词") {
            SharedPromptEditorView(
                text: $model.draft.negativePrompt,
                mode: $model.negativeEditorMode,
                tagDraft: $model.negativeTagDraft,
                focus: $negativeFocus,
                placeholder: String(localized: "负向提示词"),
                weightStyle: .numeric(allowsNegative: true),
                tagCatalog: tagCatalog,
                showsInlineModeToggle: true,
                isEmbeddedInForm: true,
                showsToolbarOnlyWhenFocused: true,
                embeddedMinHeight: 72,
                embeddedLineLimit: 2...6,
                isMagicRunning: model.magicState.isRunning(for: .negative),
                canUndoMagic: model.magicState.canUndo(for: .negative),
                magicPreviousText: model.magicState.previousText(for: .negative),
                magicSuccessCount: model.negativeMagicSuccessCount,
                magicErrorCount: model.negativeMagicErrorCount,
                customPromptPresets: effectiveCustomPromptPresets,
                onRunMagic: magicHandler,
                onRequestCustomInstruction: customInstructionHandler,
                onManageAIPrompts: manageAIPromptsHandler,
                onCancelMagic: model.cancelMagicPrompt,
                onUndoMagic: model.undoMagicPrompt,
                onCommitTagDraft: {
                    model.commitNegativeTagDraft()
                    scheduleSuggestions()
                },
                onAdjustWeight: { model.adjustWeight(for: .negative, strengthen: $0, selection: $1) },
                onUpdateTag: { model.updateTag(for: .negative, at: $0, newText: $1) },
                onAdjustTagWeight: { model.adjustTagWeight(for: .negative, at: $0, step: $1) },
                onResetTagWeight: { model.resetTagWeight(for: .negative, at: $0) },
                onToggleTagDisabled: { model.toggleTagDisabled(for: .negative, at: $0) },
                onRemoveTag: { model.removeTag(for: .negative, at: $0) },
                onMoveTag: { model.moveTag(for: .negative, from: $0, to: $1) },
                onFormat: { model.formatPrompt(for: .negative) },
                onClear: { model.clearPrompt(for: .negative, animation: suggestionVisibilityAnimation) },
                leadingActions: { EmptyView() },
                trailingActions: { keyboardDismissButton(for: .negative) }
            )
            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        }
    }

    private func keyboardDismissButton(for target: PromptSegment) -> some View {
        Button {
            switch target {
            case .positive:
                model.commitPositiveTagDraft()
                positiveFocus = nil
            case .negative:
                model.commitNegativeTagDraft()
                negativeFocus = nil
            }
        } label: {
            Image(systemName: AppSymbols.keyboardDismiss)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 32, height: 32)
                .background(Color(.tertiarySystemFill), in: .capsule)
                .contentShape(.capsule.inset(by: -6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("收起键盘")
    }

    @ViewBuilder
    private var vibeReferencesSection: some View {
        ForEach(model.draft.vibeItems.enumerated(), id: \.element.id) { index, item in
            vibeItemSection(index: index, itemID: item.id)
        }

        if model.draft.vibeItems.count < StylePresetDraft.maxVibeAttachmentCount {
            Section {
                PhotosPicker(
                    selection: $vibePickerItems,
                    maxSelectionCount: max(1, StylePresetDraft.maxVibeAttachmentCount - model.draft.vibeItems.count),
                    matching: .images
                ) {
                    HStack {
                        Label("添加风格参考图", systemImage: AppSymbols.add)
                        Spacer()
                        FormAttachmentCountLabel(
                            current: model.draft.vibeItems.count,
                            maximum: StylePresetDraft.maxVibeAttachmentCount
                        )
                    }
                }

                Button {
                    model.isVibeFileImporterPresented = true
                } label: {
                    Label("导入 Vibe 文件", systemImage: AppSymbols.folder)
                }
            } header: {
                if model.draft.vibeItems.isEmpty {
                    Text("风格参考图")
                }
            }
        }
    }

    @ViewBuilder
    private func vibeItemSection(index: Int, itemID: UUID) -> some View {
        if let itemIndex = model.draft.vibeItems.firstIndex(where: { $0.id == itemID }) {
            let item = model.draft.vibeItems[itemIndex]
            Section {
                FormAttachmentHeaderRow(
                    title: item.displayName ?? String(localized: "风格参考 \((index + 1).formatted())"),
                    showsPreencodedBadge: item.hasPreencodedVector
                ) {
                    vibeThumbnail(for: item, maxPixelSize: 160)
                } trailing: {
                    FormAttachmentRemoveButton(accessibilityLabel: "移除风格参考图") {
                        model.removeVibeItem(id: itemID, animation: transitionAnimation)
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
            } header: {
                if index == 0 {
                    Text("风格参考图")
                }
            }
        }
    }

    private func vibeItemBinding<Value>(
        id: UUID,
        keyPath: WritableKeyPath<RecipeVibeDraftItem, Value>,
        default fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { model.draft.vibeItems.first(where: { $0.id == id })?[keyPath: keyPath] ?? fallback },
            set: { newValue in
                guard let liveIndex = model.draft.vibeItems.firstIndex(where: { $0.id == id }) else { return }
                model.draft.vibeItems[liveIndex][keyPath: keyPath] = newValue
            }
        )
    }

    @ViewBuilder
    private func vibeThumbnail(for item: RecipeVibeDraftItem, maxPixelSize: Int) -> some View {
        if let data = item.imageData, !data.isEmpty {
            DataImageView(data: data, contentMode: .fill, maxPixelSize: maxPixelSize)
        } else if let fileName = item.existingFileName, !fileName.isEmpty {
            GalleryThumbnailView(
                fileName: fileName,
                imageFiles: recipeImageFiles,
                maxPixelSize: maxPixelSize
            )
        } else {
            Rectangle()
                .fill(Color(.tertiarySystemFill))
                .overlay {
                    Image(systemName: AppSymbols.stylePreset)
                        .foregroundStyle(.secondary)
                }
        }
    }

    private func tagSelectionChip(_ tag: String) -> some View {
        let isSelected = model.draft.selectedSourceTags.contains(tag)
        let normalizedKey = GRDBTagCatalogRepository.normalizeCanonicalTag(tag)
        let translation = model.sourceTagTranslations[normalizedKey]
        return Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.16)) {
                model.draft.toggleSourceTag(tag)
            }
        } label: {
            HStack(spacing: 4) {
                Text(tag)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                if let translation, !translation.isEmpty {
                    Text(translation)
                        .font(.caption2)
                        .foregroundStyle(isSelected ? Color.accentColor.opacity(0.8) : Color.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                isSelected ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                in: .capsule
            )
            .overlay {
                if isSelected {
                    Capsule()
                        .strokeBorder(Color.accentColor.opacity(0.42), lineWidth: 1)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(AppPressButtonStyle.chip)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func handleFocusOrTextChange() {
        model.handleFocusOrTextChange(
            positiveFocus: positiveFocus,
            negativeFocus: negativeFocus,
            animation: suggestionVisibilityAnimation
        )
    }

    private func scheduleSuggestions() {
        model.scheduleSuggestions(
            positiveFocus: positiveFocus,
            negativeFocus: negativeFocus,
            animation: suggestionVisibilityAnimation
        )
    }

    private func presentCustomInstruction(for target: PromptSegment) {
        if model.presentCustomInstruction(for: target) {
            positiveFocus = nil
            negativeFocus = nil
            isNameFocused = false
        }
    }

    private func requestImg2PromptFromPhotoPicker() {
        positiveFocus = nil
        negativeFocus = nil
        isNameFocused = false
        model.isImg2PromptPhotoPickerPresented = true
    }

    private func handlePostChildSheetDismiss() {
        model.handlePostChildSheetDismiss(
            onOpenLLMSettings: {
                guard let onOpenLLMSettings else { return }
                clearAllFocusAndDismiss()
                onOpenLLMSettings()
            },
            onOpenAIPromptSettings: {
                openAIPromptSettings()
            }
        )
    }

    private func openAIPromptSettings() {
        guard let onOpenAIPromptSettings else { return }
        clearAllFocusAndDismiss()
        onOpenAIPromptSettings()
    }

    private func runMagic(_ request: AIPromptExecutionRequest, for target: PromptSegment) {
        model.runMagicPrompt(request, for: target) { segment in
            guard positiveFocus == nil, negativeFocus == nil, !isNameFocused else { return }
            switch segment {
            case .positive:
                positiveFocus = model.positiveEditorMode == .text ? .text : .draft
            case .negative:
                negativeFocus = model.negativeEditorMode == .text ? .text : .draft
            }
        }
    }

    private func clearAllFocusAndDismiss() {
        positiveFocus = nil
        negativeFocus = nil
        isNameFocused = false
        dismiss()
    }

    private func closeSheet() {
        model.cancelMagicPrompt()
        clearAllFocusAndDismiss()
    }

    private func savePreset() {
        let finalized = model.prepareDraftForSave()
        onSave(finalized)
        dismiss()
    }
}

#if DEBUG
    #Preview {
        let record = GalleryRecord(
            fileName: "preview.png",
            formatRawValue: "png",
            width: 832,
            height: 1216,
            modelIdentifier: "nai-diffusion-4-5-full",
            prompt: "1girl, silver hair, ciloranko, rella, painterly, film grain, masterpiece",
            negativePrompt: "",
            snapshotData: Data()
        )
        StylePresetEditorSheet(
            draft: .fromGalleryRecord(record),
            imageFiles: InMemoryImageFileStore(),
            recipeImageFiles: InMemoryImageFileStore(),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            onSave: { _ in }
        )
    }
#endif
