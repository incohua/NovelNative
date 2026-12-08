import NovelCore
import SwiftUI

/// 生成页画风 / 画师串预设选择与管理面板（纯提示词复用）。
struct StylePresetPickerSheet: View {
    @Bindable var model: GenerateModel
    var presentationMode: PanelPresentationMode = .sheet
    @Binding var createPresetTrigger: UUID?
    var onSchedulePostSheetAction: ((@escaping () -> Void) -> Void)?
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
        createPresetTrigger: Binding<UUID?> = .constant(nil),
        onSchedulePostSheetAction: ((@escaping () -> Void) -> Void)? = nil
    ) {
        self.model = model
        self.presentationMode = presentationMode
        _createPresetTrigger = createPresetTrigger
        self.onSchedulePostSheetAction = onSchedulePostSheetAction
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
                    if model.activeStylePresetID != nil {
                        Section {
                            Button("取消套用配方", role: .destructive, action: clearActivePreset)
                        }
                    }

                    if !displayedPresets.isEmpty {
                        Section {
                            ForEach(displayedPresets) { preset in
                                presetRow(preset)
                            }
                            .onDelete(perform: deletePresets)
                        }
                    }
                }
                .overlay {
                    if displayedPresets.isEmpty && hasSearchQuery {
                        ContentUnavailableView.search(text: searchText)
                    }
                }
            }
        }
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

    private func presetRow(_ preset: StylePreset) -> some View {
        let isSelected = model.activeStylePresetID == preset.id
        return HStack(spacing: 12) {
            Button {
                togglePresetSelection(preset.id, isSelected: isSelected)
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
                                .foregroundStyle(.primary)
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
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if preset.hasVibeAttachments {
                            Label("\(preset.vibeCount.formatted()) 张风格参考", systemImage: AppSymbols.photo)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    if isSelected {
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
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }

    private func togglePresetSelection(_ id: UUID, isSelected: Bool) {
        presetSelectionFeedbackCount += 1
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

    private func deletePresets(at offsets: IndexSet) {
        let current = displayedPresets
        let ids = offsets.compactMap { index in
            current.indices.contains(index) ? current[index].id : nil
        }
        withAnimation(transitionAnimation) {
            for id in ids {
                model.deleteStylePreset(id: id)
            }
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
