import NovelCore
import PhotosUI
import SwiftUI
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
    @State private var editorDraft: StylePresetDraft?
    @State private var pendingAfterEditorDismiss: (() -> Void)?
    @State private var isImportPhotoPickerPresented = false
    @State private var selectedImportPhotoItem: PhotosPickerItem?
    @State private var isImportFileImporterPresented = false
    @State private var importAlertMessage: String?
    @State private var importTask: Task<Void, Never>?
    @State private var reorderFeedbackCount = 0
    @State private var batchDeleteFeedbackCount = 0
    @State private var isConfirmingBatchDelete = false
    @State private var presetSelectionFeedbackCount = 0
    @State private var containerWidth: CGFloat = 0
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

    private var visiblePresets: [StylePreset] {
        model.filteredStylePresets(
            filter: selectedFilter,
            sortOrder: sortOrder,
            searchText: searchText,
            matchedCatalogEnglishTags: matchedCatalogEnglishTags
        )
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
        !isSelecting && !model.stylePresets.isEmpty
    }

    private var isSelecting: Bool {
        editMode.isEditing
    }

    private var canReorderRecipes: Bool {
        isSelecting && selectedFilter == .all && !hasSearchQuery && visiblePresets.count > 1
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.stylePresets.isEmpty {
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
            .animation(transitionAnimation, value: model.stylePresets.isEmpty)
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
                if !model.stylePresets.isEmpty {
                    filterStrip
                        .transition(.opacity)
                }
            }
            .safeAreaBar(edge: .bottom) {
                if isSelecting {
                    selectionBatchBar
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .bottom))
                        )
                }
            }
            .animation(modeTransitionAnimation, value: isSelecting)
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
                        .accessibilityIdentifier(AccessibilityID.Recipe.addMenu)

                        Menu {
                            Button("整理配方", systemImage: AppSymbols.select, action: enterSelectionMode)
                                .disabled(model.stylePresets.isEmpty)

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
                        .accessibilityIdentifier(AccessibilityID.Recipe.moreMenu)
                    }
                }
            }
            .toolbarVisibility(isSelecting ? .hidden : .automatic, for: .tabBar)
            .onChange(of: isSelecting) { _, selecting in
                if !selecting {
                    isConfirmingBatchDelete = false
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
                let matched = await model.searchRecipeCatalogEnglishTags(for: trimmed)
                guard !Task.isCancelled else { return }
                matchedCatalogEnglishTags = matched
            }
            .onChange(of: model.stylePresets.map(\.id)) { _, currentIDs in
                let validIDs = Set(currentIDs)
                selectedIDs = selectedIDs.intersection(validIDs)
                if validIDs.isEmpty && isSelecting {
                    editMode = .inactive
                }
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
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
    }

    private var selectionBatchBar: some View {
        let shareItems = model.shareItemsForStylePresets(ids: selectedIDs, orderedBy: visiblePresets)
        let hasSelection = !selectedIDs.isEmpty
        let allFavorited = model.areAllStylePresetsFavorited(ids: selectedIDs)
        return GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Group {
                    if shareItems.isEmpty {
                        Image(systemName: AppSymbols.share)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.tertiary)
                            .frame(width: 48, height: 48)
                    } else {
                        ShareLink(
                            items: shareItems,
                            preview: { item in SharePreview<Never, Never>(item.preset.name) },
                            label: {
                                Image(systemName: AppSymbols.share)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .frame(width: 48, height: 48)
                                    .contentShape(.circle)
                            }
                        )
                        .buttonStyle(.plain)
                        .accessibilityLabel("批量导出分享")
                    }
                }
                .glassEffect(shareItems.isEmpty ? .regular : .regular.interactive(), in: .circle)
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
            .swipeActions(edge: .trailing, allowsFullSwipe: !isSelecting) {
                if !isSelecting {
                    Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                        deleteRecipe(preset.id)
                    }
                    Button("编辑", systemImage: AppSymbols.edit) {
                        editorDraft = .fromExisting(preset)
                    }
                    .tint(.accentColor)
                    Button("创建副本", systemImage: AppSymbols.duplicate) {
                        duplicateRecipe(preset.id)
                    }
                    .tint(.indigo)
                }
            }
            .swipeActions(edge: .leading, allowsFullSwipe: !isSelecting) {
                if !isSelecting {
                    Button("应用并去生成", systemImage: AppSymbols.sparkles) {
                        presetSelectionFeedbackCount += 1
                        onApplyAndGoToGenerate(preset.id)
                    }
                    .tint(.accentColor)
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
        let isActive = model.activeStylePresetID == preset.id
        if isSelecting {
            recipeSummaryContent(preset, isActive: false)
                .padding(.vertical, 4)
        } else {
            HStack(spacing: 12) {
                Button {
                    toggleRecipe(preset.id)
                } label: {
                    recipeSummaryContent(preset, isActive: isActive)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)

                Button("编辑 \(preset.name)", systemImage: AppSymbols.edit) {
                    editorDraft = .fromExisting(preset)
                }
                .labelStyle(.iconOnly)
                .font(.subheadline)
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 32, height: 32)
                .contentShape(.rect)
                .buttonStyle(.borderless)
                .accessibilityIdentifier(AccessibilityID.Recipe.rowEditButton)
            }
            .padding(.vertical, 4)
        }
    }

    private func recipeSummaryContent(_ preset: StylePreset, isActive: Bool) -> some View {
        HStack(spacing: 12) {
            RecipeCoverThumbnailView(
                preset: preset,
                galleryImageFiles: model.imageFiles,
                recipeImageFiles: model.recipeImageFiles,
                maxPixelSize: 180
            )
            .frame(width: 52, height: 68)
            .clipShape(.rect(cornerRadius: 10))
            .overlay(alignment: .bottomTrailing) {
                if preset.hasVibeAttachments {
                    Text(preset.vibeCount.formatted())
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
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
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if preset.isFavorite {
                        Image(systemName: AppSymbols.favoriteFilled)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .accessibilityLabel("已收藏")
                    }

                    if isActive {
                        Image(systemName: AppSymbols.selectedFilled)
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                            .geometryGroup()
                            .transition(activeIndicatorTransition)
                            .accessibilityLabel("当前已应用")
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
                        .contentTransition(.numericText())
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func recipeActionMenuContent(for preset: StylePreset) -> some View {
        Button("应用并去生成", systemImage: AppSymbols.sparkles) {
            presetSelectionFeedbackCount += 1
            onApplyAndGoToGenerate(preset.id)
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
        model.moveStylePresets(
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
            model.toggleFavoriteStylePresets(ids: selectedIDs)
        }
    }

    private func duplicateSelectedRecipes() {
        guard !selectedIDs.isEmpty else { return }
        let idsToDuplicate = selectedIDs
        withAnimation(modeTransitionAnimation) {
            _ = model.duplicateStylePresets(ids: idsToDuplicate)
            selectedIDs.removeAll()
            editMode = .inactive
        }
    }

    private func deleteSelectedRecipes() {
        guard !selectedIDs.isEmpty else { return }
        batchDeleteFeedbackCount += 1
        let idsToDelete = selectedIDs
        withAnimation(modeTransitionAnimation) {
            model.deleteStylePresets(ids: idsToDelete)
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
            model.toggleFavoriteStylePreset(id: id)
        }
    }

    private func duplicateRecipe(_ id: UUID) {
        withAnimation(transitionAnimation) {
            _ = model.duplicateStylePreset(id: id)
        }
    }

    private func deleteRecipe(_ id: UUID) {
        batchDeleteFeedbackCount += 1
        withAnimation(transitionAnimation) {
            model.deleteStylePreset(id: id)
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

    private func handlePostEditorDismiss() {
        guard let action = pendingAfterEditorDismiss else { return }
        pendingAfterEditorDismiss = nil
        action()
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
