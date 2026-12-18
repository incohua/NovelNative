import Foundation
import NovelCore
import Observation
import SwiftUI

/// 独立配方库子域 Model：
/// 承载画风配方的持久化索引、草稿封面与预编码 Vibe 落盘、孤立文件清理、收藏/归档/复制/拖拽排序、
/// 5 秒可撤销删除定时器与中英标签反查筛选，避免配方管理状态与生图工作台状态互相牵连。
@MainActor
@Observable
final class RecipeLibraryModel {
    private(set) var stylePresets: [StylePreset]
    private(set) var pendingRecipeDeletion: StylePresetUndoDeletion?

    @ObservationIgnored var onStylePresetRenamed: ((UUID, String) -> Void)?
    @ObservationIgnored var onPendingRecipeDeletionChanged: ((Set<UUID>) -> Void)?
    @ObservationIgnored var onStylePresetsPermanentlyDeleted: ((Set<UUID>) -> Void)?
    @ObservationIgnored var onInvalidatedPresetIDs: ((Set<UUID>) -> Void)?
    @ObservationIgnored var onPruneRecipeVibeCache: ((Set<String>) -> Void)?
    @ObservationIgnored var onActionError: ((String) -> Void)?
    @ObservationIgnored var currentActiveSelectionProvider: (() -> (activeID: UUID?, comparisonID: UUID?))?
    @ObservationIgnored var onRestoreActiveSelection: ((UUID?, UUID?) -> Void)?

    let imageFiles: any GalleryImageFileStore
    let recipeImageFiles: any GalleryImageFileStore
    let tagCatalog: any TagCatalogQuerying
    private let stylePresetStore: StylePresetStore
    @ObservationIgnored private var pendingRecipeDeletionCommitTask: Task<Void, Never>?

    init(
        stylePresetStore: StylePresetStore,
        imageFiles: any GalleryImageFileStore,
        recipeImageFiles: any GalleryImageFileStore,
        tagCatalog: any TagCatalogQuerying
    ) {
        self.stylePresetStore = stylePresetStore
        self.imageFiles = imageFiles
        self.recipeImageFiles = recipeImageFiles
        self.tagCatalog = tagCatalog
        self.stylePresets = stylePresetStore.loadAll()
    }

    /// 是否存在至少一个已归档配方。
    var hasArchivedStylePresets: Bool {
        stylePresets.contains(where: \.isArchived)
    }

    /// 当前是否存在至少两套未归档配方可供开启双配方对比。
    var canUseStyleComparison: Bool {
        stylePresets.lazy.filter { !$0.isArchived }.prefix(2).count >= 2
    }

    func preset(id: UUID) -> StylePreset? {
        stylePresets.first { $0.id == id }
    }

    func saveStylePreset(_ preset: StylePreset) {
        let removedCandidates: [String]
        let previousName: String?
        if let index = stylePresets.firstIndex(where: { $0.id == preset.id }) {
            previousName = stylePresets[index].name
            removedCandidates = stylePresets[index].referencedRecipeImageFileNames
            stylePresets[index] = preset
        } else {
            previousName = nil
            removedCandidates = []
            stylePresets.insert(preset, at: 0)
        }
        stylePresetStore.saveAll(stylePresets)
        if preset.isArchived {
            onInvalidatedPresetIDs?([preset.id])
        }
        cleanupOrphanedRecipeImages(candidates: removedCandidates)
        if let previousName, previousName != preset.name {
            onStylePresetRenamed?(preset.id, preset.name)
        }
    }

    /// 调整配方的自定义排列顺序并立即持久化至 `StylePresetStore`（供整理态 `.onMove` 拖拽调序调用）。
    /// 当存在已归档配方或当前列表仅展示筛选子集时，仅在可见 ID 对应的原始槽位内重排，避免索引空间错位打乱未展示项。
    func moveStylePresets(
        currentVisibleOrder: [UUID]? = nil,
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) {
        guard !source.isEmpty, stylePresets.count > 1 else { return }
        if let currentVisibleOrder, !currentVisibleOrder.isEmpty {
            let presetsByID = Dictionary(uniqueKeysWithValues: stylePresets.map { ($0.id, $0) })
            var reorderedVisibleIDs = currentVisibleOrder.filter { presetsByID[$0] != nil }
            guard reorderedVisibleIDs.count > 1 else { return }
            let validSource = IndexSet(source.filter { $0 < reorderedVisibleIDs.count })
            guard !validSource.isEmpty else { return }
            let clampedDestination = min(max(0, destination), reorderedVisibleIDs.count)
            reorderedVisibleIDs.move(fromOffsets: validSource, toOffset: clampedDestination)

            let visibleSet = Set(reorderedVisibleIDs)
            var nextIterator = reorderedVisibleIDs.makeIterator()
            stylePresets = stylePresets.map { preset in
                guard visibleSet.contains(preset.id),
                    let nextID = nextIterator.next(),
                    let replacement = presetsByID[nextID]
                else {
                    return preset
                }
                return replacement
            }
            stylePresetStore.saveAll(stylePresets)
            return
        }
        stylePresets.move(fromOffsets: source, toOffset: destination)
        stylePresetStore.saveAll(stylePresets)
    }

    /// 统一保存画风配方草稿：将新选取的示例图与 Vibe 参考图写入独立 `recipeImageFiles` 目录，并在编辑替换后清理孤立文件。
    @discardableResult
    func saveStylePreset(draft: StylePresetDraft) -> StylePreset? {
        var resolvedCoverFileName = draft.coverImageFileName
        var didMaterializeGalleryCover = false
        var resolvedAttachments: [StylePresetVibeAttachment] = []
        var newlyWrittenFileNames: [String] = []

        if let coverData = draft.coverImageData, !coverData.isEmpty {
            let coverFileName = Self.makeRecipeCoverFileName(for: coverData)
            do {
                try recipeImageFiles.saveImageData(coverData, fileName: coverFileName)
                newlyWrittenFileNames.append(coverFileName)
                resolvedCoverFileName = coverFileName
            } catch {
                Log.storage.error("保存配方示例图失败: \(String(describing: error))")
                onActionError?(String(localized: "保存配方示例图失败，请稍后重试"))
                return nil
            }
        } else if resolvedCoverFileName == nil,
            let galleryThumbName = draft.thumbnailFileName,
            !galleryThumbName.isEmpty,
            let copiedGalleryData = try? imageFiles.loadImageData(fileName: galleryThumbName),
            !copiedGalleryData.isEmpty
        {
            // 图库存配方时将封面独立复制到 recipeImageFiles，避免后续清空图库导致配方封面悬挂失效
            let coverFileName = Self.makeRecipeCoverFileName(for: copiedGalleryData)
            do {
                try recipeImageFiles.saveImageData(copiedGalleryData, fileName: coverFileName)
                newlyWrittenFileNames.append(coverFileName)
                resolvedCoverFileName = coverFileName
                didMaterializeGalleryCover = true
            } catch {
                Log.storage.error("复制图库封面至配方目录失败: \(String(describing: error))")
            }
        }

        for item in draft.vibeItems.prefix(StylePresetDraft.maxVibeAttachmentCount) {
            var resolvedImageFileName = item.existingFileName ?? ""
            if let data = item.imageData, !data.isEmpty {
                let fileName = Self.makeRecipeVibeFileName(for: data)
                do {
                    try recipeImageFiles.saveImageData(data, fileName: fileName)
                    newlyWrittenFileNames.append(fileName)
                    resolvedImageFileName = fileName
                } catch {
                    Log.storage.error("保存配方 Vibe 参考图失败: \(String(describing: error))")
                    for written in newlyWrittenFileNames {
                        try? recipeImageFiles.deleteImage(fileName: written)
                    }
                    onActionError?(String(localized: "保存配方参考图失败，请稍后重试"))
                    return nil
                }
            }

            var resolvedPreencodedFileName = item.existingPreencodedFileName
            var resolvedModelKeys = item.preencodedModelKeys
            var resolvedSignatures = item.preencodedSignatures
            if let preencodedFile = item.preencodedFile, !preencodedFile.supportedModelKeys.isEmpty {
                do {
                    let encodedJSON = try VibeTransferDocument.single(preencodedFile).encode()
                    let preencodedName = Self.makeRecipeVibePreencodedFileName(for: item.id)
                    try recipeImageFiles.saveImageData(encodedJSON, fileName: preencodedName)
                    newlyWrittenFileNames.append(preencodedName)
                    resolvedPreencodedFileName = preencodedName
                    resolvedModelKeys = preencodedFile.supportedModelKeys
                    resolvedSignatures = preencodedFile.supportedEncodingSignatures
                } catch {
                    Log.storage.error("保存配方预编码 Vibe 文件失败: \(String(describing: error))")
                    for written in newlyWrittenFileNames {
                        try? recipeImageFiles.deleteImage(fileName: written)
                    }
                    onActionError?(String(localized: "保存配方预编码文件失败，请稍后重试"))
                    return nil
                }
            } else if let existingPreencodedName = resolvedPreencodedFileName,
                resolvedSignatures == nil,
                let raw = try? recipeImageFiles.loadImageData(fileName: existingPreencodedName),
                let doc = try? VibeTransferDocument.decode(from: raw),
                let file = doc.files.first
            {
                resolvedModelKeys = file.supportedModelKeys
                resolvedSignatures = file.supportedEncodingSignatures
            }

            let hasImage = !resolvedImageFileName.isEmpty
            let hasPreencoded = resolvedPreencodedFileName != nil
            guard hasImage || hasPreencoded else { continue }

            resolvedAttachments.append(
                StylePresetVibeAttachment(
                    id: item.id,
                    imageFileName: resolvedImageFileName,
                    strength: item.strength,
                    informationExtracted: item.informationExtracted,
                    displayName: item.displayName,
                    preencodedFileName: resolvedPreencodedFileName,
                    preencodedModelKeys: resolvedModelKeys,
                    preencodedSignatures: resolvedSignatures,
                    isEncodingOnly: item.isEncodingOnly
                )
            )
        }

        let preset = draft.toPreset(
            vibeAttachments: resolvedAttachments,
            coverImageFileName: resolvedCoverFileName,
            clearLegacyThumbnail: didMaterializeGalleryCover
        )
        saveStylePreset(preset)
        return preset
    }

    /// 编辑并保存配方草稿时保留既有收藏与归档状态（`StylePresetDraft` 不携带收藏/归档标记）。
    @discardableResult
    func saveStylePresetPreservingFavorite(draft: StylePresetDraft) -> StylePreset? {
        let existing = stylePresets.first { $0.id == draft.id }
        let wasFavorite = existing?.isFavorite ?? false
        let wasArchived = existing?.isArchived ?? false
        guard var saved = saveStylePreset(draft: draft) else {
            return nil
        }
        if saved.isFavorite != wasFavorite || saved.isArchived != wasArchived {
            saved.isFavorite = wasFavorite
            saved.isArchived = wasArchived
            saveStylePreset(saved)
        }
        return saved
    }

    /// 切换单个配方的收藏状态，不影响当前已激活的套用状态。
    func toggleFavoriteStylePreset(id: UUID) {
        guard var preset = stylePresets.first(where: { $0.id == id }) else { return }
        preset.isFavorite.toggle()
        saveStylePreset(preset)
    }

    /// 切换单个配方的归档状态；归档正在激活的配方时通知外层取消套用。
    func toggleArchiveStylePreset(id: UUID) {
        guard let existing = stylePresets.first(where: { $0.id == id }) else { return }
        setArchiveStylePreset(id: id, isArchived: !existing.isArchived)
    }

    /// 设置单个配方的归档状态；归档正在激活的配方时通知外层取消套用。
    func setArchiveStylePreset(id: UUID, isArchived: Bool) {
        guard var preset = stylePresets.first(where: { $0.id == id }), preset.isArchived != isArchived else { return }
        preset.isArchived = isArchived
        saveStylePreset(preset)
    }

    /// 批量设置指定配方的收藏状态。
    func setFavoriteStylePresets(ids: Set<UUID>, isFavorite: Bool) {
        guard !ids.isEmpty else { return }
        let targets = stylePresets.filter { ids.contains($0.id) && $0.isFavorite != isFavorite }
        for var preset in targets {
            preset.isFavorite = isFavorite
            saveStylePreset(preset)
        }
    }

    /// 批量切换收藏：若所选配方已全部收藏则统一取消，否则全部设为收藏。
    func toggleFavoriteStylePresets(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let shouldFavorite = !areAllStylePresetsFavorited(ids: ids)
        setFavoriteStylePresets(ids: ids, isFavorite: shouldFavorite)
    }

    /// 判断所选有效配方是否全部处于已收藏状态。
    func areAllStylePresetsFavorited(ids: Set<UUID>) -> Bool {
        let targets = stylePresets.filter { ids.contains($0.id) }
        return !targets.isEmpty && targets.allSatisfy(\.isFavorite)
    }

    /// 基于既有配方创建独立副本（新 UUID、防重名后缀与独立附件 ID，共享已落盘图片引用）。
    @discardableResult
    func duplicateStylePreset(id: UUID) -> StylePreset? {
        guard let source = stylePresets.first(where: { $0.id == id }) else { return nil }
        let duplicateAttachments = source.vibeAttachments.map { attachment in
            StylePresetVibeAttachment(
                id: UUID(),
                imageFileName: attachment.imageFileName,
                strength: attachment.strength,
                informationExtracted: attachment.informationExtracted,
                displayName: attachment.displayName,
                preencodedFileName: attachment.preencodedFileName,
                preencodedModelKeys: attachment.preencodedModelKeys,
                preencodedSignatures: attachment.preencodedSignatures,
                isEncodingOnly: attachment.isEncodingOnly
            )
        }
        let copy = StylePreset(
            id: UUID(),
            name: makeDuplicateStylePresetName(basedOn: source.name),
            positivePrompt: source.positivePrompt,
            negativePrompt: source.negativePrompt,
            coverImageFileName: source.coverImageFileName,
            thumbnailFileName: source.thumbnailFileName,
            createdAt: .now,
            vibeAttachments: duplicateAttachments,
            isFavorite: false
        )
        saveStylePreset(copy)
        return copy
    }

    /// 批量创建选中配方的副本，保持原有相对顺序插入顶部。
    @discardableResult
    func duplicateStylePresets(ids: Set<UUID>) -> [StylePreset] {
        guard !ids.isEmpty else { return [] }
        let orderedSourceIDs = stylePresets.filter { ids.contains($0.id) }.map(\.id)
        var created: [StylePreset] = []
        created.reserveCapacity(orderedSourceIDs.count)
        for id in orderedSourceIDs.reversed() {
            if let copy = duplicateStylePreset(id: id) {
                created.append(copy)
            }
        }
        return created.reversed()
    }

    func deleteStylePreset(id: UUID) {
        let didExist = stylePresets.contains { $0.id == id }
        let removedCandidates =
            stylePresets
            .filter { $0.id == id }
            .flatMap(\.referencedRecipeImageFileNames)
        stylePresets.removeAll { $0.id == id }
        onInvalidatedPresetIDs?([id])
        stylePresetStore.saveAll(stylePresets)
        cleanupOrphanedRecipeImages(candidates: removedCandidates)
        if didExist {
            onStylePresetsPermanentlyDeleted?([id])
        }
    }

    /// 批量删除多个配方，并自动清理失活激活态与孤立配方文件。
    func deleteStylePresets(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let existingIDs = stylePresets.filter { ids.contains($0.id) }.map(\.id)
        for id in existingIDs {
            deleteStylePreset(id: id)
        }
    }

    /// 可撤销删除一个或多个配方：立即从列表移除并保存索引，暂留磁盘图片文件直至撤销窗口到期或显式提交。
    func deleteStylePresetsWithUndo(
        ids: Set<UUID>,
        previousActiveStylePresetID: UUID? = nil,
        previousComparisonStylePresetID: UUID? = nil,
        autoCommitDelay: Duration? = .seconds(5)
    ) {
        guard !ids.isEmpty else { return }
        if pendingRecipeDeletion != nil {
            commitPendingRecipeDeletion()
        }

        var entries: [StylePresetUndoDeletion.Entry] = []
        for (index, preset) in stylePresets.enumerated() where ids.contains(preset.id) {
            entries.append(.init(preset: preset, originalIndex: index))
        }
        guard !entries.isEmpty else { return }

        let currentSelection = currentActiveSelectionProvider?()
        let resolvedPreviousActiveID = previousActiveStylePresetID ?? currentSelection?.activeID
        let resolvedPreviousComparisonID = previousComparisonStylePresetID ?? currentSelection?.comparisonID

        stylePresets.removeAll { ids.contains($0.id) }
        onInvalidatedPresetIDs?(ids)
        stylePresetStore.saveAll(stylePresets)

        let deletion = StylePresetUndoDeletion(
            entries: entries,
            previousActiveStylePresetID: resolvedPreviousActiveID,
            previousComparisonStylePresetID: resolvedPreviousComparisonID
        )
        pendingRecipeDeletion = deletion
        onPendingRecipeDeletionChanged?(Set(entries.map(\.preset.id)))
        pendingRecipeDeletionCommitTask?.cancel()
        if let autoCommitDelay {
            let deletionID = deletion.id
            pendingRecipeDeletionCommitTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: autoCommitDelay)
                } catch {
                    return
                }
                guard let self, self.pendingRecipeDeletion?.id == deletionID else { return }
                self.commitPendingRecipeDeletion()
            }
        } else {
            pendingRecipeDeletionCommitTask = nil
        }
    }

    /// 撤销最近一次配方删除：按原顺序精确恢复配方并通知外层还原激活态，关联封面与 Vibe 文件完好保留。
    @discardableResult
    func undoPendingRecipeDeletion() -> Bool {
        pendingRecipeDeletionCommitTask?.cancel()
        pendingRecipeDeletionCommitTask = nil
        guard let pending = pendingRecipeDeletion else { return false }
        pendingRecipeDeletion = nil

        for entry in pending.entries.sorted(by: { $0.originalIndex < $1.originalIndex }) {
            guard !stylePresets.contains(where: { $0.id == entry.preset.id }) else { continue }
            let targetIndex = min(max(0, entry.originalIndex), stylePresets.count)
            stylePresets.insert(entry.preset, at: targetIndex)
        }

        onRestoreActiveSelection?(
            pending.previousActiveStylePresetID,
            pending.previousComparisonStylePresetID
        )

        stylePresetStore.saveAll(stylePresets)
        onPendingRecipeDeletionChanged?([])
        return true
    }

    /// 提交待撤销的配方删除，正式清理不再被引用的封面图、Vibe 磁盘文件及图库配方归属标签（不影响已生成图片）。
    func commitPendingRecipeDeletion() {
        pendingRecipeDeletionCommitTask?.cancel()
        pendingRecipeDeletionCommitTask = nil
        guard let pending = pendingRecipeDeletion else { return }
        let deletedIDs = Set(pending.entries.map(\.preset.id))
        pendingRecipeDeletion = nil
        cleanupOrphanedRecipeImages(candidates: pending.referencedRecipeImageFileNames)
        onPendingRecipeDeletionChanged?([])
        if !deletedIDs.isEmpty {
            onStylePresetsPermanentlyDeleted?(deletedIDs)
        }
    }

    /// 记录服务端最新预编码产出的配方 Vibe 附件文件与模型签名，并持久化至 `StylePresetStore`。
    func recordPersistedRecipeVibePreencoding(
        attachmentID: UUID,
        fileName: String,
        modelKeys: [String],
        signatures: [String]
    ) {
        var didMutate = false
        for presetIndex in stylePresets.indices {
            guard
                let attachmentIndex = stylePresets[presetIndex].vibeAttachments.firstIndex(where: {
                    $0.id == attachmentID
                })
            else {
                continue
            }
            stylePresets[presetIndex].vibeAttachments[attachmentIndex].preencodedFileName = fileName
            stylePresets[presetIndex].vibeAttachments[attachmentIndex].preencodedModelKeys = modelKeys
            stylePresets[presetIndex].vibeAttachments[attachmentIndex].preencodedSignatures = signatures
            didMutate = true
        }
        if didMutate {
            stylePresetStore.saveAll(stylePresets)
        }
    }

    /// 清理不再被任何有效配方或待撤销快照引用的磁盘封面图与预编码 Vibe 文件。
    func cleanupOrphanedRecipeImages(candidates: [String]) {
        guard !candidates.isEmpty else { return }
        var referenced = Set(stylePresets.flatMap(\.referencedRecipeImageFileNames))
        if let pending = pendingRecipeDeletion {
            referenced.formUnion(pending.referencedRecipeImageFileNames)
        }
        let orphans = Array(Set(candidates)).filter { !referenced.contains($0) }
        guard !orphans.isEmpty else { return }
        for fileName in orphans {
            do {
                try recipeImageFiles.deleteImage(fileName: fileName)
            } catch {
                Log.storage.error("清理孤立配方图片失败: \(String(describing: error))")
            }
        }
        GalleryImagePipeline.removeCachedImages(for: orphans, imageFiles: recipeImageFiles)
        onPruneRecipeVibeCache?(Set(orphans))
    }

    /// 按当前可见顺序（默认回退存储顺序）为选中的配方构造批量 PNG 分享卡导出项。
    func shareItemsForStylePresets(
        ids: Set<UUID>,
        orderedBy visiblePresets: [StylePreset]? = nil
    ) -> [RecipeCardShareItem] {
        guard !ids.isEmpty else { return [] }
        let source = visiblePresets ?? stylePresets
        return
            source
            .filter { ids.contains($0.id) }
            .map { preset in
                RecipeCardShareItem(
                    preset: preset,
                    galleryImageFiles: imageFiles,
                    recipeImageFiles: recipeImageFiles
                )
            }
    }

    /// 异步通过离线词库将中文/前缀关键词反查为规范英文标签集合，供配方提示词匹配复用。
    func searchRecipeCatalogEnglishTags(for query: String, limit: Int = 24) async -> Set<String> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let items = (try? await tagCatalog.searchTags(prefix: trimmed, limit: limit)) ?? []
        return Set(
            items
                .map { GRDBTagCatalogRepository.normalizeCanonicalTag($0.insertionTag) }
                .filter { !$0.isEmpty }
        )
    }

    /// 按筛选条件、搜索词（含词库反查英文标签）及排序方向返回当前可见配方列表。
    func filteredStylePresets(
        filter: RecipeFilter = .all,
        sortOrder: RecipeSortOrder = .custom,
        searchText: String = "",
        matchedCatalogEnglishTags: Set<String> = [],
        prioritizeFavorites: Bool = false
    ) -> [StylePreset] {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = stylePresets.enumerated().filter { _, preset in
            matchesRecipeFilter(preset, filter: filter)
                && matchesRecipeSearch(
                    preset,
                    trimmedQuery: trimmedQuery,
                    matchedCatalogEnglishTags: matchedCatalogEnglishTags
                )
        }

        return
            filtered
            .sorted { lhs, rhs in
                if prioritizeFavorites && lhs.element.isFavorite != rhs.element.isFavorite {
                    return lhs.element.isFavorite
                }
                switch sortOrder {
                case .custom:
                    return lhs.offset < rhs.offset
                case .newestFirst:
                    if lhs.element.createdAt != rhs.element.createdAt {
                        return lhs.element.createdAt > rhs.element.createdAt
                    }
                    return lhs.offset < rhs.offset
                case .oldestFirst:
                    if lhs.element.createdAt != rhs.element.createdAt {
                        return lhs.element.createdAt < rhs.element.createdAt
                    }
                    return lhs.offset > rhs.offset
                }
            }
            .map(\.element)
    }

    private func matchesRecipeFilter(_ preset: StylePreset, filter: RecipeFilter) -> Bool {
        switch filter {
        case .all:
            !preset.isArchived
        case .favorites:
            !preset.isArchived && preset.isFavorite
        case .withVibe:
            !preset.isArchived && preset.hasVibeAttachments
        case .archived:
            preset.isArchived
        }
    }

    private func matchesRecipeSearch(
        _ preset: StylePreset,
        trimmedQuery: String,
        matchedCatalogEnglishTags: Set<String>
    ) -> Bool {
        guard !trimmedQuery.isEmpty else { return true }
        if preset.name.localizedStandardContains(trimmedQuery)
            || preset.positivePrompt.localizedStandardContains(trimmedQuery)
            || preset.negativePrompt.localizedStandardContains(trimmedQuery)
        {
            return true
        }
        let matchesAttachment = preset.vibeAttachments.contains { attachment in
            if let displayName = attachment.displayName,
                displayName.localizedStandardContains(trimmedQuery)
            {
                return true
            }
            return attachment.imageFileName.localizedStandardContains(trimmedQuery)
        }
        if matchesAttachment {
            return true
        }
        if !matchedCatalogEnglishTags.isEmpty {
            let positiveTokens = Self.normalizedRecipePromptTokens(from: preset.positivePrompt)
            if !positiveTokens.isDisjoint(with: matchedCatalogEnglishTags) {
                return true
            }
            let negativeTokens = Self.normalizedRecipePromptTokens(from: preset.negativePrompt)
            if !negativeTokens.isDisjoint(with: matchedCatalogEnglishTags) {
                return true
            }
        }
        return false
    }

    private func makeDuplicateStylePresetName(basedOn rawName: String) -> String {
        let baseName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let copySuffix = String(localized: "副本")
        let fallbackBase = baseName.isEmpty ? String(localized: "配方") : baseName
        let existingNames = Set(stylePresets.map(\.name))
        let firstCandidate = "\(fallbackBase) \(copySuffix)"
        if !existingNames.contains(firstCandidate) {
            return firstCandidate
        }
        var index = 2
        while existingNames.contains("\(firstCandidate) \(index)") {
            index += 1
        }
        return "\(firstCandidate) \(index)"
    }

    private static func normalizedRecipePromptTokens(from prompt: String) -> Set<String> {
        let separators = CharacterSet(charactersIn: ",，、\n")
        return Set(
            prompt
                .components(separatedBy: separators)
                .map { GRDBTagCatalogRepository.normalizeCanonicalTag($0) }
                .filter { !$0.isEmpty }
        )
    }

    private static func makeRecipeCoverFileName(for data: Data) -> String {
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let ext = isPNG ? "png" : "jpg"
        return "recipe-cover-\(UUID().uuidString.lowercased()).\(ext)"
    }

    private static func makeRecipeVibeFileName(for data: Data) -> String {
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let ext = isPNG ? "png" : "jpg"
        return "recipe-vibe-\(UUID().uuidString.lowercased()).\(ext)"
    }

    private static func makeRecipeVibePreencodedFileName(for id: UUID) -> String {
        ReferenceAndCanvasModel.makeRecipeVibePreencodedFileName(for: id)
    }
}
