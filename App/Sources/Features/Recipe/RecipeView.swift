import NovelCore
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 底部「配方」独立 Tab：集中管理统一画风配方（画风提示词 + 可选 Vibe 风格参考图）并一键套用生图。
struct RecipeView: View {
    @Bindable var model: GenerateModel
    let onApplyAndGoToGenerate: (UUID) -> Void
    var onSelectionModeChanged: ((Bool) -> Void)?

    @State private var selectedFilter: RecipeFilter = .all
    @State private var sortOrder: RecipeSortOrder = .custom
    @State private var searchText = ""
    @State private var matchedCatalogEnglishTags: Set<String> = []
    @State private var editMode: EditMode = .inactive
    @State private var selectedIDs: Set<UUID> = []
    @State private var detailPresetID: UUID?
    @State private var editorDraft: StylePresetDraft?
    @State private var pendingAfterDetailDismiss: (() -> Void)?
    @State private var pendingAfterEditorDismiss: (() -> Void)?
    @State private var isImportPhotoPickerPresented = false
    @State private var selectedImportPhotoItem: PhotosPickerItem?
    @State private var isImportFileImporterPresented = false
    @State private var importAlertMessage: String?
    @State private var importTask: Task<Void, Never>?
    @State private var batchShareTask: Task<Void, Never>?
    @State private var isExportingBatchShare = false
    @State private var deferredModalTask: Task<Void, Never>?
    @State private var reorderFeedbackCount = 0
    @State private var batchDeleteFeedbackCount = 0
    @State private var isConfirmingBatchDelete = false
    @State private var presetSelectionFeedbackCount = 0
    @State private var containerWidth: CGFloat = 0
    @State private var visiblePresetsCache = VisiblePresetsCache()
    @Namespace private var recipeGlassNamespace
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRegularLayout: Bool {
        horizontalSizeClass == .regular
    }

    /// Regular 宽下居中收敛至舒适阅读宽度，同时保持原生 `List` 全宽滚动与手势。
    private var regularHorizontalMargin: CGFloat? {
        guard isRegularLayout, containerWidth > 760 else { return nil }
        return max(20, ((containerWidth - 720) / 2).rounded())
    }

    private var filterStripHorizontalPadding: CGFloat {
        regularHorizontalMargin ?? 16
    }

    private var isShowingImportAlert: Binding<Bool> {
        Binding(
            get: { importAlertMessage != nil },
            set: { isPresented in
                if !isPresented {
                    importAlertMessage = nil
                }
            }
        )
    }

    private var modeTransitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.28, extraBounce: 0)
    }

    private var chipAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2, extraBounce: 0)
    }

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    private var activeIndicatorTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity)
    }

    private var recipes: RecipeLibraryModel {
        model.recipes
    }

    private var visiblePresets: [StylePreset] {
        let key = VisiblePresetsCacheKey(
            presets: recipes.stylePresets,
            filter: selectedFilter,
            sortOrder: sortOrder,
            searchText: searchText,
            matchedCatalogEnglishTags: matchedCatalogEnglishTags
        )
        return visiblePresetsCache.presets(for: key) {
            recipes.filteredStylePresets(
                filter: selectedFilter,
                sortOrder: sortOrder,
                searchText: searchText,
                matchedCatalogEnglishTags: matchedCatalogEnglishTags
            )
        }
    }

    private var navigationTitle: String {
        guard isSelecting else { return String(localized: "配方") }
        if selectedIDs.isEmpty {
            return String(localized: "整理配方")
        }
        return String(localized: "已选 \(selectedIDs.count.formatted()) 项")
    }

    private var areAllVisibleSelected: Bool {
        guard !visiblePresets.isEmpty else { return false }
        return visiblePresets.allSatisfy { selectedIDs.contains($0.id) }
    }

    private var hasSearchQuery: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isSearchBarMounted: Bool {
        !isSelecting && !recipes.stylePresets.isEmpty
    }

    private var isSelecting: Bool {
        editMode.isEditing
    }

    private var activeDetailPreset: StylePreset? {
        guard let detailPresetID else { return nil }
        return recipes.preset(id: detailPresetID)
    }

    private var isDetailSheetPresented: Binding<Bool> {
        Binding(
            get: { activeDetailPreset != nil },
            set: { isPresented in
                if !isPresented {
                    detailPresetID = nil
                }
            }
        )
    }

    private var canReorderRecipes: Bool {
        isSelecting && selectedFilter == .all && !hasSearchQuery && visiblePresets.count > 1
    }

    var body: some View {
        NavigationStack {
            Group {
                if recipes.stylePresets.isEmpty {
                    ContentUnavailableView {
                        Label("暂无配方", systemImage: AppSymbols.stylePreset)
                    } actions: {
                        Button("新建配方", action: presentNewRecipe)
                            .buttonStyle(.borderedProminent)
                    }
                    .transition(.opacity)
                } else {
                    recipeList
                        .overlay {
                            if visiblePresets.isEmpty {
                                filteredEmptyOverlay
                                    .transition(.opacity)
                            }
                        }
                        .animation(transitionAnimation, value: visiblePresets.isEmpty)
                        .animation(transitionAnimation, value: selectedFilter)
                        .animation(transitionAnimation, value: sortOrder)
                        .transition(.opacity)
                }
            }
            .animation(transitionAnimation, value: recipes.stylePresets.isEmpty)
            .background {
                if !isSelecting && editorDraft == nil && detailPresetID == nil {
                    Button("新建配方", action: presentNewRecipe)
                        .keyboardShortcut("n", modifiers: .command)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                containerWidth = width
            }
            .modifier(
                RecipeConditionalSearchableModifier(
                    isMounted: isSearchBarMounted,
                    isRegular: isRegularLayout,
                    searchText: $searchText
                )
            )
            .navigationTitle(navigationTitle)
            .toolbarTitleDisplayMode(isRegularLayout ? .large : .inlineLarge)
            .appRootInlineLargeHeader()
            .appTopFilterBar(isRegularLayout: isRegularLayout) {
                if !recipes.stylePresets.isEmpty {
                    filterStrip
                        .transition(.opacity)
                }
            }
            .safeAreaBar(edge: .bottom) {
                VStack(spacing: 8) {
                    if let pendingDeletion = recipes.pendingRecipeDeletion {
                        UndoToastBanner(
                            message: pendingDeletion.bannerMessage,
                            undoAccessibilityIdentifier: AccessibilityID.Recipe.undoDeleteButton,
                            onUndo: undoRecipeDeletion,
                            onDismiss: commitRecipeDeletion
                        )
                    }

                    if isSelecting {
                        selectionBatchBar
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .opacity.combined(with: .move(edge: .bottom))
                            )
                    }
                }
                .padding(.bottom, !isSelecting && recipes.pendingRecipeDeletion != nil ? 8 : 0)
            }
            .animation(modeTransitionAnimation, value: isSelecting)
            .animation(transitionAnimation, value: recipes.pendingRecipeDeletion?.id)
            .toolbar {
                if isSelecting {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(areAllVisibleSelected ? "取消全选" : "全选", action: toggleSelectAll)
                            .disabled(visiblePresets.isEmpty)
                    }

                    ToolbarSpacer(.fixed, placement: .topBarTrailing)

                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成", action: exitSelectionMode)
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Menu {
                            Button("新建配方", systemImage: AppSymbols.add, action: presentNewRecipe)

                            Divider()

                            Button("从相册导入…", systemImage: AppSymbols.photo) {
                                isImportPhotoPickerPresented = true
                            }
                            Button("从文件导入…", systemImage: AppSymbols.folder) {
                                isImportFileImporterPresented = true
                            }
                        } label: {
                            Label("添加配方", systemImage: AppSymbols.add)
                        }
                        .menuOrder(.fixed)
                        .accessibilityIdentifier(AccessibilityID.Recipe.addMenu)

                        Menu {
                            Button("整理配方", systemImage: AppSymbols.select, action: enterSelectionMode)
                                .disabled(recipes.stylePresets.isEmpty)

                            Picker("排序方式", selection: $sortOrder) {
                                ForEach(RecipeSortOrder.allCases, id: \.self) { order in
                                    Label(order.title, systemImage: order.symbolName)
                                        .tag(order)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label("更多操作", systemImage: AppSymbols.more)
                        }
                        .menuOrder(.fixed)
                        .accessibilityIdentifier(AccessibilityID.Recipe.moreMenu)
                    }
                }
            }
            .toolbarVisibility(isSelecting ? .hidden : .automatic, for: .tabBar)
            .onChange(of: isSelecting) { _, selecting in
                if !selecting {
                    isConfirmingBatchDelete = false
                    batchShareTask?.cancel()
                    batchShareTask = nil
                    isExportingBatchShare = false
                    if !selectedIDs.isEmpty {
                        selectedIDs.removeAll()
                    }
                }
                onSelectionModeChanged?(selecting)
            }
            .sensoryFeedback(.selection, trigger: presetSelectionFeedbackCount)
            .sensoryFeedback(.selection, trigger: reorderFeedbackCount)
            .sensoryFeedback(.impact(weight: .medium), trigger: batchDeleteFeedbackCount)
            .task(id: searchText) {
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
                let matched = await recipes.searchRecipeCatalogEnglishTags(for: trimmed)
                guard !Task.isCancelled else { return }
                matchedCatalogEnglishTags = matched
            }
            .onChange(of: recipes.stylePresets.map(\.id)) { _, currentIDs in
                let validIDs = Set(currentIDs)
                selectedIDs = selectedIDs.intersection(validIDs)
                if validIDs.isEmpty && isSelecting {
                    editMode = .inactive
                }
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
                batchShareTask?.cancel()
                batchShareTask = nil
                isExportingBatchShare = false
                deferredModalTask?.cancel()
                deferredModalTask = nil
            }
            .photosPicker(
                isPresented: $isImportPhotoPickerPresented,
                selection: $selectedImportPhotoItem,
                matching: .images
            )
            .onChange(of: selectedImportPhotoItem) { _, newItem in
                guard let newItem else { return }
                selectedImportPhotoItem = nil
                importRecipeFromPhotoItem(newItem)
            }
            .fileImporter(
                isPresented: $isImportFileImporterPresented,
                allowedContentTypes: NovelUTTypes.recipeImportTypes
            ) { result in
                handleRecipeFileImportResult(result)
            }
            .alert("提示", isPresented: isShowingImportAlert) {
                Button("好", role: .cancel) {
                    importAlertMessage = nil
                }
            } message: {
                if let importAlertMessage {
                    Text(importAlertMessage)
                }
            }
            .sheet(
                isPresented: isDetailSheetPresented,
                onDismiss: handlePostDetailDismiss
            ) {
                if let preset = activeDetailPreset {
                    RecipeDetailSheet(
                        preset: preset,
                        isActive: model.activeStylePresetID == preset.id,
                        galleryImageFiles: model.imageFiles,
                        recipeImageFiles: model.recipeImageFiles,
                        onApplyAndGoToGenerate: {
                            pendingAfterDetailDismiss = {
                                presetSelectionFeedbackCount += 1
                                onApplyAndGoToGenerate(preset.id)
                            }
                        },
                        onToggleActive: {
                            toggleRecipe(preset.id)
                        },
                        onEdit: {
                            pendingAfterDetailDismiss = {
                                editorDraft = .fromExisting(preset)
                            }
                        },
                        onToggleFavorite: {
                            toggleFavorite(preset.id)
                        },
                        onToggleArchive: {
                            toggleArchive(preset.id)
                        },
                        onDuplicate: {
                            duplicateRecipe(preset.id)
                        },
                        onDelete: {
                            deleteRecipe(preset.id)
                        }
                    )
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
    }

    @ViewBuilder
    private var filteredEmptyOverlay: some View {
        if hasSearchQuery {
            ContentUnavailableView.search(text: searchText)
        } else if selectedFilter == .archived {
            ContentUnavailableView("暂无归档配方", systemImage: AppSymbols.archive)
        } else {
            ContentUnavailableView("无匹配配方", systemImage: AppSymbols.filterEmpty)
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(RecipeFilter.allCases, id: \.self) { filter in
                        let isSelected = selectedFilter == filter
                        Button {
                            withAnimation(chipAnimation) {
                                selectedFilter = filter
                            }
                        } label: {
                            Text(filter.title)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            isSelected ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
                            in: .capsule
                        )
                    }
                }
            }
            .padding(.horizontal, filterStripHorizontalPadding)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private var selectionBatchBar: some View {
        let hasSelection = !selectedIDs.isEmpty
        let allFavorited = recipes.areAllStylePresetsFavorited(ids: selectedIDs)
        return GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button(action: presentBatchShareSheet) {
                    Group {
                        if isExportingBatchShare {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: AppSymbols.share)
                                .font(.body.weight(.medium))
                                .foregroundStyle(hasSelection ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        }
                    }
                    .frame(width: 48, height: 48)
                    .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .disabled(!hasSelection || isExportingBatchShare)
                .accessibilityLabel("批量导出分享")
                .glassEffect(
                    hasSelection && !isExportingBatchShare ? .regular.interactive() : .regular,
                    in: .circle
                )
                .glassEffectID("recipe-selection-share-action", in: recipeGlassNamespace)

                HStack(spacing: 0) {
                    Button {
                        toggleFavoriteForSelected()
                    } label: {
                        Image(systemName: allFavorited ? AppSymbols.favoriteFilled : AppSymbols.favorite)
                            .font(.body.weight(.medium))
                            .foregroundStyle(
                                !hasSelection
                                    ? AnyShapeStyle(.tertiary)
                                    : (allFavorited ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                            )
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasSelection)
                    .accessibilityLabel(allFavorited ? "取消收藏所选" : "批量收藏")

                    Button {
                        duplicateSelectedRecipes()
                    } label: {
                        Image(systemName: AppSymbols.duplicate)
                            .font(.body.weight(.medium))
                            .foregroundStyle(hasSelection ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasSelection)
                    .accessibilityLabel("创建副本")
                }
                .glassEffect(hasSelection ? .regular.interactive() : .regular, in: .capsule)
                .glassEffectID("recipe-selection-primary-actions", in: recipeGlassNamespace)

                Button {
                    isConfirmingBatchDelete = true
                } label: {
                    Image(systemName: AppSymbols.delete)
                        .font(.body.weight(.medium))
                        .foregroundStyle(hasSelection ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
                        .frame(width: 48, height: 48)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .disabled(!hasSelection)
                .glassEffect(hasSelection ? .regular.interactive() : .regular, in: .circle)
                .glassEffectID("recipe-selection-delete-action", in: recipeGlassNamespace)
                .anchoredDestructiveActionSheet(
                    isPresented: $isConfirmingBatchDelete,
                    title: String(localized: "删除选中的 \(selectedIDs.count.formatted()) 个配方？"),
                    confirmTitle: String(localized: "删除配方"),
                    onConfirm: deleteSelectedRecipes
                )
                .onChange(of: hasSelection) { _, newValue in
                    if !newValue {
                        isConfirmingBatchDelete = false
                    }
                }
                .accessibilityLabel("删除所选")
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var recipeList: some View {
        let selectionBinding: Binding<Set<UUID>>? = isSelecting ? $selectedIDs : nil
        let editModeValue: Binding<EditMode>? = $editMode
        let list = List(selection: selectionBinding) {
            if !visiblePresets.isEmpty {
                Section {
                    ForEach(visiblePresets) { preset in
                        configuredRecipeRow(preset)
                    }
                    .onMove(perform: moveRecipes)
                    .moveDisabled(!canReorderRecipes)
                }
            }
        }
        return
            list
            .contentMargins(.horizontal, regularHorizontalMargin, for: .scrollContent)
            .environment(\EnvironmentValues.editMode, editModeValue)
    }

    private func configuredRecipeRow(_ preset: StylePreset) -> some View {
        recipeRow(preset)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !isSelecting {
                    Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                        deleteRecipe(preset.id)
                    }
                    Button(
                        preset.isArchived ? "取消归档" : "归档",
                        systemImage: preset.isArchived ? AppSymbols.unarchive : AppSymbols.archive
                    ) {
                        toggleArchive(preset.id)
                    }
                    .tint(.orange)
                    Button("创建副本", systemImage: AppSymbols.duplicate) {
                        duplicateRecipe(preset.id)
                    }
                    .tint(.indigo)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                if !isSelecting {
                    if !preset.isArchived {
                        Button("应用并去生成", systemImage: AppSymbols.sparkles) {
                            presetSelectionFeedbackCount += 1
                            onApplyAndGoToGenerate(preset.id)
                        }
                        .tint(.accentColor)
                    }
                    Button(
                        preset.isFavorite ? "取消收藏" : "收藏",
                        systemImage: preset.isFavorite ? AppSymbols.unfavorite : AppSymbols.favorite
                    ) {
                        toggleFavorite(preset.id)
                    }
                    .tint(.pink)
                }
            }
            .contextMenu {
                if !isSelecting {
                    recipeActionMenuContent(for: preset)
                }
            }
    }

    @ViewBuilder
    private func recipeRow(_ preset: StylePreset) -> some View {
        if isSelecting {
            recipeSummaryContent(preset, showsActiveIndicator: false)
                .padding(.vertical, 4)
        } else {
            HStack(spacing: 12) {
                Button {
                    detailPresetID = preset.id
                } label: {
                    recipeSummaryContent(preset, showsActiveIndicator: true)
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
                .accessibilityIdentifier(AccessibilityID.Recipe.rowEditButton)
            }
            .padding(.vertical, 4)
        }
    }

    private func recipeSummaryContent(_ preset: StylePreset, showsActiveIndicator: Bool) -> some View {
        HStack(spacing: 12) {
            RecipeCoverThumbnailView(
                preset: preset,
                galleryImageFiles: recipes.imageFiles,
                recipeImageFiles: recipes.recipeImageFiles,
                maxPixelSize: 180
            )
            .frame(width: 52, height: 68)
            .clipShape(.rect(cornerRadius: 10))
            .overlay(alignment: .bottomTrailing) {
                if preset.hasVibeAttachments {
                    Text(preset.vibeCount.formatted())
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.65), in: .capsule)
                        .padding(4)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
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

                    if showsActiveIndicator {
                        RecipeActiveIndicatorLeaf(
                            model: model,
                            presetID: preset.id,
                            transition: activeIndicatorTransition
                        )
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
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func recipeActionMenuContent(for preset: StylePreset) -> some View {
        if !preset.isArchived {
            Button("应用并去生成", systemImage: AppSymbols.sparkles) {
                presetSelectionFeedbackCount += 1
                onApplyAndGoToGenerate(preset.id)
            }
        }
        Button(
            preset.isFavorite ? "取消收藏" : "收藏",
            systemImage: preset.isFavorite ? AppSymbols.unfavorite : AppSymbols.favorite
        ) {
            toggleFavorite(preset.id)
        }
        Button("编辑", systemImage: AppSymbols.edit) {
            editorDraft = .fromExisting(preset)
        }
        Button("创建副本", systemImage: AppSymbols.duplicate) {
            duplicateRecipe(preset.id)
        }
        ShareLink(
            item: RecipeCardShareItem(
                preset: preset,
                galleryImageFiles: model.imageFiles,
                recipeImageFiles: model.recipeImageFiles
            ),
            preview: SharePreview(preset.name)
        ) {
            Label("分享配方卡", systemImage: AppSymbols.share)
        }
        if preset.hasPreencodedVibes {
            ShareLink(
                item: VibeDocumentShareItem(
                    preset: preset,
                    recipeImageFiles: model.recipeImageFiles
                ),
                preview: SharePreview(preset.name)
            ) {
                Label("导出 Vibe 文件", systemImage: AppSymbols.share)
            }
        }
        Divider()
        Button(
            preset.isArchived ? "取消归档" : "归档",
            systemImage: preset.isArchived ? AppSymbols.unarchive : AppSymbols.archive
        ) {
            toggleArchive(preset.id)
        }
        Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
            deleteRecipe(preset.id)
        }
    }

    private func enterSelectionMode() {
        withAnimation(modeTransitionAnimation) {
            searchText = ""
            selectedIDs.removeAll()
            editMode = .active
        }
    }

    private func exitSelectionMode() {
        withAnimation(modeTransitionAnimation) {
            editMode = .inactive
            selectedIDs.removeAll()
        }
    }

    private func moveRecipes(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        reorderFeedbackCount += 1
        recipes.moveStylePresets(
            currentVisibleOrder: visiblePresets.map(\.id),
            fromOffsets: offsets,
            toOffset: destination
        )
        if sortOrder != .custom {
            sortOrder = .custom
        }
    }

    private func toggleSelectAll() {
        guard !visiblePresets.isEmpty else { return }
        let visibleIDs = Set(visiblePresets.map(\.id))
        withAnimation(chipAnimation) {
            if areAllVisibleSelected {
                selectedIDs.subtract(visibleIDs)
            } else {
                selectedIDs.formUnion(visibleIDs)
            }
        }
    }

    private func toggleFavoriteForSelected() {
        guard !selectedIDs.isEmpty else { return }
        withAnimation(transitionAnimation) {
            recipes.toggleFavoriteStylePresets(ids: selectedIDs)
        }
    }

    private func duplicateSelectedRecipes() {
        guard !selectedIDs.isEmpty else { return }
        let idsToDuplicate = selectedIDs
        withAnimation(modeTransitionAnimation) {
            _ = recipes.duplicateStylePresets(ids: idsToDuplicate)
            selectedIDs.removeAll()
            editMode = .inactive
        }
    }

    private func deleteSelectedRecipes() {
        guard !selectedIDs.isEmpty else { return }
        batchDeleteFeedbackCount += 1
        let idsToDelete = selectedIDs
        withAnimation(modeTransitionAnimation) {
            model.deleteStylePresetsWithUndo(ids: idsToDelete)
            selectedIDs.removeAll()
            editMode = .inactive
        }
    }

    private func toggleRecipe(_ id: UUID) {
        presetSelectionFeedbackCount += 1
        withAnimation(transitionAnimation) {
            if model.activeStylePresetID == id {
                model.clearStylePreset()
            } else {
                model.selectStylePreset(id)
            }
        }
    }

    private func toggleFavorite(_ id: UUID) {
        withAnimation(transitionAnimation) {
            recipes.toggleFavoriteStylePreset(id: id)
        }
    }

    private func toggleArchive(_ id: UUID) {
        withAnimation(transitionAnimation) {
            recipes.toggleArchiveStylePreset(id: id)
        }
    }

    private func duplicateRecipe(_ id: UUID) {
        withAnimation(transitionAnimation) {
            _ = recipes.duplicateStylePreset(id: id)
        }
    }

    private func deleteRecipe(_ id: UUID) {
        batchDeleteFeedbackCount += 1
        withAnimation(transitionAnimation) {
            model.deleteStylePresetsWithUndo(ids: [id])
        }
    }

    private func undoRecipeDeletion() {
        withAnimation(transitionAnimation) {
            _ = recipes.undoPendingRecipeDeletion()
        }
    }

    private func commitRecipeDeletion() {
        withAnimation(transitionAnimation) {
            recipes.commitPendingRecipeDeletion()
        }
    }

    /// 仅在点击批量分享时按需在后台生成 PNG 配方卡临时文件并呈现原生 `UIActivityViewController`，避免勾选期间每帧 O(N) 重分配。
    private func presentBatchShareSheet() {
        guard !isExportingBatchShare else { return }
        let shareItems = recipes.shareItemsForStylePresets(ids: selectedIDs, orderedBy: visiblePresets)
        guard !shareItems.isEmpty else { return }

        isExportingBatchShare = true
        batchShareTask?.cancel()
        batchShareTask = Task {
            defer {
                isExportingBatchShare = false
                batchShareTask = nil
            }
            var exportURLs: [URL] = []
            exportURLs.reserveCapacity(shareItems.count)
            for item in shareItems {
                guard !Task.isCancelled else { return }
                if let url = try? await RecipeCardShareItem.writeTemporaryExportFile(for: item) {
                    exportURLs.append(url)
                }
            }
            guard !Task.isCancelled else { return }
            guard !exportURLs.isEmpty else {
                importAlertMessage = String(localized: "导出配方分享卡失败，请稍后重试")
                return
            }
            guard let root = ModalPresentationCoordinator.activeRootViewController() else {
                return
            }
            var presenter = root
            while let presented = presenter.presentedViewController, !presented.isBeingDismissed {
                presenter = presented
            }
            let activityController = UIActivityViewController(
                activityItems: exportURLs,
                applicationActivities: nil
            )
            if let popover = activityController.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(
                    x: presenter.view.bounds.midX,
                    y: max(44, presenter.view.bounds.maxY - 88),
                    width: 1,
                    height: 1
                )
                popover.permittedArrowDirections = .down
            }
            presenter.present(activityController, animated: true)
        }
    }

    private func handlePostDetailDismiss() {
        guard let action = pendingAfterDetailDismiss else { return }
        pendingAfterDetailDismiss = nil
        deferredModalTask?.cancel()
        deferredModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
            action()
            deferredModalTask = nil
        }
    }

    private func presentNewRecipe() {
        editorDraft = .newBlank()
    }

    private func importRecipeFromPhotoItem(_ item: PhotosPickerItem) {
        importTask?.cancel()
        importTask = Task {
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
                    guard !Task.isCancelled else { return }
                    importAlertMessage = String(localized: "无法读取所选图片文件")
                    return
                }
                guard !Task.isCancelled else { return }
                let result = try await RecipeAndVibeImportLoader.loadForRecipeTab(from: rawData)
                guard !Task.isCancelled else { return }
                await waitForImportPickerDismissal()
                guard !Task.isCancelled else { return }
                presentDraft(for: result)
            } catch let error as RecipeAndVibeImportLoader.ImportError {
                guard !Task.isCancelled else { return }
                importAlertMessage = RecipeAndVibeImportLoader.userFacingMessage(for: error)
            } catch {
                guard !Task.isCancelled else { return }
                importAlertMessage = String(localized: "无法读取所选图片文件")
            }
        }
    }

    private func handleRecipeFileImportResult(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url):
            importTask?.cancel()
            importTask = Task {
                do throws(RecipeAndVibeImportLoader.ImportError) {
                    let loaded = try await RecipeAndVibeImportLoader.loadForRecipeTab(fromSecurityScopedURL: url)
                    guard !Task.isCancelled else { return }
                    await waitForImportPickerDismissal()
                    guard !Task.isCancelled else { return }
                    presentDraft(for: loaded)
                } catch {
                    guard !Task.isCancelled else { return }
                    importAlertMessage = RecipeAndVibeImportLoader.userFacingMessage(for: error)
                }
            }
        case .failure:
            importAlertMessage = String(localized: "无法打开所选文件")
        }
    }

    private func presentDraft(for result: RecipeAndVibeImportLoader.ImportResult) {
        switch result {
        case .recipeCard(let payload):
            editorDraft = .fromRecipeCardPayload(payload)
        case .vibeDocument(let document, let suggestedName):
            editorDraft = .fromVibeDocument(document, suggestedName: suggestedName)
        case .imageMetadata(let metadata, let previewData):
            editorDraft = .fromImportedMetadata(metadata, coverImageData: previewData)
        }
    }

    private func waitForImportPickerDismissal() async {
        while isImportPhotoPickerPresented || isImportFileImporterPresented {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        await ModalPresentationCoordinator.waitUntilReadyToPresent(maxWait: .milliseconds(500))
    }

    private func handlePostEditorDismiss() {
        guard let action = pendingAfterEditorDismiss else { return }
        pendingAfterEditorDismiss = nil
        deferredModalTask?.cancel()
        deferredModalTask = ModalPresentationCoordinator.scheduleAfterDismissal {
            action()
            deferredModalTask = nil
        }
    }
}

/// 隔离 `GenerateModel.activeStylePresetID` 订阅的最小叶子图标，避免配方页外层订阅生图工作台状态。
private struct RecipeActiveIndicatorLeaf: View {
    let model: GenerateModel
    let presetID: UUID
    let transition: AnyTransition

    var body: some View {
        if model.activeStylePresetID == presetID {
            Image(systemName: AppSymbols.selectedFilled)
                .font(.subheadline)
                .foregroundStyle(.tint)
                .geometryGroup()
                .transition(transition)
                .accessibilityLabel("当前已应用")
        }
    }
}

/// 按需挂载配方页原生搜索：Regular 融入顶栏避免与居中列表错位，Compact 下拉列表自然呼出，多选态或空列表时卸载。
private struct RecipeConditionalSearchableModifier: ViewModifier {
    let isMounted: Bool
    let isRegular: Bool
    @Binding var searchText: String

    func body(content: Content) -> some View {
        if isMounted {
            content.searchable(
                text: $searchText,
                placement: isRegular ? .toolbar : .navigationBarDrawer(displayMode: .automatic),
                prompt: "名称、提示词或中文标签"
            )
        } else {
            content
        }
    }
}

private struct VisiblePresetsCacheKey: Equatable {
    let presets: [StylePreset]
    let filter: RecipeFilter
    let sortOrder: RecipeSortOrder
    let searchText: String
    let matchedCatalogEnglishTags: Set<String>
}

@MainActor
private final class VisiblePresetsCache {
    private var lastKey: VisiblePresetsCacheKey?
    private var cachedPresets: [StylePreset] = []

    func presets(for key: VisiblePresetsCacheKey, compute: () -> [StylePreset]) -> [StylePreset] {
        if lastKey == key {
            return cachedPresets
        }
        let result = compute()
        lastKey = key
        cachedPresets = result
        return result
    }
}

#if DEBUG
    #Preview {
        let model = GenerateModel.preview(
            stylePresetStore: .inMemory([
                StylePreset(
                    name: "赛博夜景",
                    positivePrompt: "artist:wlop, cinematic lighting, film grain, masterpiece",
                    vibeAttachments: [
                        StylePresetVibeAttachment(imageFileName: "preview-vibe.jpg")
                    ],
                    isFavorite: true
                ),
                StylePreset(
                    name: "纯 Vibe 氛围",
                    positivePrompt: "",
                    vibeAttachments: [
                        StylePresetVibeAttachment(imageFileName: "preview-vibe-1.jpg"),
                        StylePresetVibeAttachment(imageFileName: "preview-vibe-2.jpg"),
                    ]
                ),
            ])
        )
        model.selectStylePreset(model.stylePresets.first?.id)
        return RecipeView(model: model, onApplyAndGoToGenerate: { _ in })
    }
#endif
