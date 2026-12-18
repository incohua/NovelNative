import NovelCore
import SwiftUI

/// 生成页画风 / 画师串预设选择与管理面板（纯提示词复用）。
struct StylePresetPickerSheet: View {
    @Bindable var model: GenerateModel
    var presentationMode: PanelPresentationMode = .sheet
    var initialComparisonMode = false
    @Binding var createPresetTrigger: UUID?
    var onSchedulePostSheetAction: ((@escaping () -> Void) -> Void)?
    @State private var isComparisonMode = false
    @State private var editorDraft: StylePresetDraft?
    @State private var pendingAfterEditorDismiss: (() -> Void)?
    @State private var searchText = ""
    @State private var matchedCatalogEnglishTags: Set<String> = []
    @State private var presetSelectionFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    init(
        model: GenerateModel,
        presentationMode: PanelPresentationMode = .sheet,
        initialComparisonMode: Bool = false,
        createPresetTrigger: Binding<UUID?> = .constant(nil),
        onSchedulePostSheetAction: ((@escaping () -> Void) -> Void)? = nil
    ) {
        self.model = model
        self.presentationMode = presentationMode
        self.initialComparisonMode = initialComparisonMode
        _createPresetTrigger = createPresetTrigger
        self.onSchedulePostSheetAction = onSchedulePostSheetAction
        _isComparisonMode = State(initialValue: initialComparisonMode || model.isStyleComparisonActive)
    }

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    private var activeIndicatorTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity)
    }

    private var showsSearchBar: Bool {
        model.stylePresets.count > 3
    }

    private var displayedPresets: [StylePreset] {
        model.filteredStylePresets(
            filter: .all,
            sortOrder: .custom,
            searchText: showsSearchBar ? searchText : "",
            matchedCatalogEnglishTags: showsSearchBar ? matchedCatalogEnglishTags : [],
            prioritizeFavorites: true
        )
    }

    private var hasSearchQuery: Bool {
        showsSearchBar && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        switch presentationMode {
        case .sheet:
            NavigationStack {
                presetBodyContent
                    .navigationTitle("配方")
                    .navigationBarTitleDisplayMode(.inline)
                    .modifier(ConditionalPresetSearchModifier(isEnabled: showsSearchBar, searchText: $searchText))
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("新建配方", systemImage: AppSymbols.add, action: presentNewPreset)
                                .labelStyle(.iconOnly)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成", action: closeSheet)
                                .buttonStyle(.borderedProminent)
                        }
                    }
            }
            .presentationSizing(.form)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        case .embedded:
            presetBodyContent
                .modifier(ConditionalPresetSearchModifier(isEnabled: showsSearchBar, searchText: $searchText))
                .onAppear {
                    if createPresetTrigger != nil {
                        createPresetTrigger = nil
                        presentNewPreset()
                    }
                }
                .onChange(of: createPresetTrigger) { _, trigger in
                    guard trigger != nil else { return }
                    createPresetTrigger = nil
                    presentNewPreset()
                }
        }
    }

    private var presetBodyContent: some View {
        Group {
            if model.stylePresets.isEmpty {
                ContentUnavailableView {
                    Label("暂无配方", systemImage: AppSymbols.stylePreset)
                } actions: {
                    Button("新建配方", action: presentNewPreset)
                        .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    if model.canUseStyleComparison {
                        Section {
                            Picker("配方模式", selection: comparisonModeBinding) {
                                Text("单配方").tag(false)
                                Text("双配方对比").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier(AccessibilityID.Generate.styleComparisonModePicker)
                        }

                        if isComparisonMode {
                            Section {
                                comparisonSlotsRow
                            }
                        }
                    }

                    if !isComparisonMode, model.activeStylePresetID != nil {
                        Section {
                            Button("取消套用配方", role: .destructive, action: clearActivePreset)
                        }
                    } else if isComparisonMode, model.activeStylePresetID != nil || model.comparisonStylePresetID != nil
                    {
                        Section {
                            Button("清空对比选择", role: .destructive, action: clearActivePreset)
                        }
                    }

                    if !displayedPresets.isEmpty {
                        Section {
                            ForEach(displayedPresets) { preset in
                                presetRow(preset)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                                            withAnimation(transitionAnimation) {
                                                model.deleteStylePresetsWithUndo(ids: [preset.id])
                                            }
                                        }
                                        Button("归档", systemImage: AppSymbols.archive) {
                                            withAnimation(transitionAnimation) {
                                                model.setArchiveStylePreset(id: preset.id, isArchived: true)
                                            }
                                        }
                                        .tint(.orange)
                                        Button("创建副本", systemImage: AppSymbols.duplicate) {
                                            withAnimation(transitionAnimation) {
                                                _ = model.duplicateStylePreset(id: preset.id)
                                            }
                                        }
                                        .tint(.indigo)
                                    }
                                    .contextMenu {
                                        Button(
                                            preset.isFavorite ? "取消收藏" : "收藏",
                                            systemImage: preset.isFavorite ? AppSymbols.unfavorite : AppSymbols.favorite
                                        ) {
                                            withAnimation(transitionAnimation) {
                                                model.toggleFavoriteStylePreset(id: preset.id)
                                            }
                                        }
                                        Button("编辑", systemImage: AppSymbols.edit) {
                                            editorDraft = .fromExisting(preset)
                                        }
                                        Button("创建副本", systemImage: AppSymbols.duplicate) {
                                            withAnimation(transitionAnimation) {
                                                _ = model.duplicateStylePreset(id: preset.id)
                                            }
                                        }
                                        Divider()
                                        Button("归档", systemImage: AppSymbols.archive) {
                                            withAnimation(transitionAnimation) {
                                                model.setArchiveStylePreset(id: preset.id, isArchived: true)
                                            }
                                        }
                                        Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                                            withAnimation(transitionAnimation) {
                                                model.deleteStylePresetsWithUndo(ids: [preset.id])
                                            }
                                        }
                                    }
                            }
                        }
                    }
                }
                .overlay {
                    if displayedPresets.isEmpty {
                        if hasSearchQuery {
                            ContentUnavailableView.search(text: searchText)
                        } else {
                            ContentUnavailableView {
                                Label("暂无可用配方", systemImage: AppSymbols.stylePreset)
                            } actions: {
                                Button("新建配方", action: presentNewPreset)
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let pendingDeletion = model.pendingRecipeDeletion {
                UndoToastBanner(
                    message: pendingDeletion.bannerMessage,
                    undoAccessibilityIdentifier: AccessibilityID.Recipe.undoDeleteButton,
                    onUndo: {
                        withAnimation(transitionAnimation) {
                            _ = model.undoPendingRecipeDeletion()
                        }
                    },
                    onDismiss: {
                        withAnimation(transitionAnimation) {
                            model.commitPendingRecipeDeletion()
                        }
                    }
                )
                .padding(.bottom, 10)
            }
        }
        .animation(transitionAnimation, value: model.pendingRecipeDeletion?.id)
        .sensoryFeedback(.selection, trigger: presetSelectionFeedbackCount)
        .task(id: searchText) {
            guard showsSearchBar else {
                matchedCatalogEnglishTags = []
                return
            }
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                matchedCatalogEnglishTags = []
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            let matched = await model.searchRecipeCatalogEnglishTags(for: trimmed)
            guard !Task.isCancelled else { return }
            matchedCatalogEnglishTags = matched
        }
        .onChange(of: showsSearchBar) { _, isEnabled in
            if !isEnabled {
                searchText = ""
                matchedCatalogEnglishTags = []
            }
        }
        .sheet(
            item: $editorDraft,
            onDismiss: handlePostEditorDismiss
        ) { draft in
            StylePresetEditorSheet(
                draft: draft,
                context: StylePresetEditorContext(
                    imageFiles: model.imageFiles,
                    recipeImageFiles: model.recipeImageFiles,
                    tagCatalog: model.tagCatalog,
                    llmSettings: model.settings.llm
                ),
                onOpenLLMSettings: {
                    pendingAfterEditorDismiss = {
                        model.onOpenLLMSettings?()
                    }
                },
                onOpenAIPromptSettings: {
                    pendingAfterEditorDismiss = {
                        model.onOpenAIPromptSettings?()
                    }
                },
                onSave: { savedDraft in
                    withAnimation(transitionAnimation) {
                        _ = model.saveStylePresetPreservingFavorite(
                            draft: savedDraft,
                            activate: savedDraft.activateAfterSave
                        )
                    }
                }
            )
        }
    }

    private var comparisonModeBinding: Binding<Bool> {
        Binding(
            get: { isComparisonMode },
            set: { enabled in
                withAnimation(transitionAnimation) {
                    isComparisonMode = enabled
                    if !enabled {
                        model.clearStyleComparison(clearAll: false)
                    }
                }
            }
        )
    }

    private var comparisonSlotsRow: some View {
        HStack(spacing: 8) {
            comparisonSlotPill(label: "A", preset: model.activeStylePreset, tint: .accentColor)

            Button("互换 A / B", systemImage: AppSymbols.swapDimensions) {
                presetSelectionFeedbackCount += 1
                withAnimation(transitionAnimation) {
                    model.swapStyleComparisonRecipes()
                }
            }
            .labelStyle(.iconOnly)
            .font(.caption.weight(.semibold))
            .foregroundStyle(model.isStyleComparisonActive ? Color.accentColor : Color(.tertiaryLabel))
            .frame(width: 36, height: 36)
            .background(Color(.tertiarySystemFill), in: .circle)
            .buttonStyle(.borderless)
            .disabled(!model.isStyleComparisonActive)

            comparisonSlotPill(label: "B", preset: model.comparisonStylePreset, tint: .indigo)
        }
        .padding(.vertical, 2)
    }

    private func comparisonSlotPill(label: String, preset: StylePreset?, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(preset == nil ? Color(.tertiaryLabel) : tint, in: .circle)

            Text(preset?.name ?? String(localized: "未选择"))
                .font(.subheadline.weight(preset == nil ? .regular : .medium))
                .foregroundStyle(preset == nil ? Color(.tertiaryLabel) : .primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: .capsule)
    }

    private func presetRow(_ preset: StylePreset) -> some View {
        let isSelectedA = model.activeStylePresetID == preset.id
        let isSelectedB = isComparisonMode && model.comparisonStylePresetID == preset.id
        let isSelected = isSelectedA || isSelectedB
        return HStack(spacing: 12) {
            Button {
                handlePresetTap(preset.id, isSelected: isSelected)
            } label: {
                HStack(spacing: 12) {
                    RecipeCoverThumbnailView(
                        preset: preset,
                        galleryImageFiles: model.imageFiles,
                        recipeImageFiles: model.recipeImageFiles,
                        maxPixelSize: 160
                    )
                    .frame(width: 42, height: 54)
                    .clipShape(.rect(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(preset.name)
                                .font(.headline)
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)

                            if preset.isFavorite {
                                Image(systemName: AppSymbols.favoriteFilled)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .accessibilityLabel("已收藏")
                            }
                        }

                        if preset.hasPositivePrompt {
                            Text(preset.positivePrompt)
                                .font(.caption)
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(2)
                        }
                        if preset.hasVibeAttachments {
                            Label("\(preset.vibeCount.formatted()) 张风格参考", systemImage: AppSymbols.photo)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                                .foregroundStyle(Color(.secondaryLabel))
                        }
                    }

                    Spacer()

                    if isComparisonMode {
                        if isSelectedA || isSelectedB {
                            Text(isSelectedA ? "A" : "B")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(isSelectedA ? Color.accentColor : Color.indigo, in: .circle)
                                .geometryGroup()
                                .transition(activeIndicatorTransition)
                        }
                    } else if isSelectedA {
                        Image(systemName: AppSymbols.copied)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                            .geometryGroup()
                            .transition(activeIndicatorTransition)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            Button("编辑 \(preset.name)", systemImage: AppSymbols.edit) {
                editorDraft = .fromExisting(preset)
            }
            .labelStyle(.iconOnly)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color(.secondaryLabel))
            .frame(width: 34, height: 34)
            .background(Color(.tertiarySystemFill), in: .circle)
            .contentShape(Circle().inset(by: -6))
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 2)
    }

    private func handlePresetTap(_ id: UUID, isSelected: Bool) {
        presetSelectionFeedbackCount += 1
        if isComparisonMode {
            withAnimation(transitionAnimation) {
                model.toggleStyleComparisonSelection(id)
            }
            return
        }
        withAnimation(transitionAnimation) {
            model.selectStylePreset(isSelected ? nil : id)
        }
        if presentationMode == .sheet {
            dismiss()
        }
    }

    private func clearActivePreset() {
        presetSelectionFeedbackCount += 1
        withAnimation(transitionAnimation) {
            model.clearStylePreset()
        }
        if presentationMode == .sheet {
            dismiss()
        }
    }

    private func presentNewPreset() {
        editorDraft = .fromCurrentGeneration(model: model)
    }

    private func closeSheet() {
        dismiss()
    }

    private func handlePostEditorDismiss() {
        guard let action = pendingAfterEditorDismiss else { return }
        pendingAfterEditorDismiss = nil
        if presentationMode == .sheet {
            if let onSchedulePostSheetAction {
                onSchedulePostSheetAction(action)
                dismiss()
            } else {
                dismiss()
                action()
            }
        } else {
            action()
        }
    }
}

private struct ConditionalPresetSearchModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var searchText: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "名称、提示词或中文标签"
            )
        } else {
            content
        }
    }
}

#if DEBUG
    #Preview {
        let model = GenerateModel.preview(
            stylePresetStore: .inMemory([
                StylePreset(
                    name: "赛博夜景",
                    positivePrompt: "artist:wlop, cinematic lighting, film grain, masterpiece",
                    isFavorite: true
                ),
                StylePreset(name: "柔和厚涂", positivePrompt: "painterly, soft shading"),
                StylePreset(name: "胶片人像", positivePrompt: "film grain, portrait"),
                StylePreset(name: "水彩氛围", positivePrompt: "watercolor, pastel"),
            ])
        )
        return StylePresetPickerSheet(model: model)
    }
#endif
