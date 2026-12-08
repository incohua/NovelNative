import Foundation
import NovelCore

/// 配方收藏、复制、批量删除以及筛选/排序/标签反查管理扩展。
extension GenerateModel {
    /// 切换单个配方的收藏状态，不影响当前已激活的套用状态。
    func toggleFavoriteStylePreset(id: UUID) {
        guard var preset = stylePresets.first(where: { $0.id == id }) else { return }
        preset.isFavorite.toggle()
        saveStylePreset(preset, activate: false)
    }

    /// 批量设置指定配方的收藏状态。
    func setFavoriteStylePresets(ids: Set<UUID>, isFavorite: Bool) {
        guard !ids.isEmpty else { return }
        let targets = stylePresets.filter { ids.contains($0.id) && $0.isFavorite != isFavorite }
        for var preset in targets {
            preset.isFavorite = isFavorite
            saveStylePreset(preset, activate: false)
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

    /// 编辑并保存配方草稿时保留既有收藏状态（`StylePresetDraft` 不携带收藏标记）。
    @discardableResult
    func saveStylePresetPreservingFavorite(
        draft: StylePresetDraft,
        activate: Bool? = nil
    ) -> StylePreset? {
        let wasFavorite = stylePresets.first { $0.id == draft.id }?.isFavorite ?? false
        guard var saved = saveStylePreset(draft: draft, activate: activate) else {
            return nil
        }
        if wasFavorite && !saved.isFavorite {
            saved.isFavorite = true
            saveStylePreset(saved, activate: activate ?? draft.activateAfterSave)
        }
        return saved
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
        saveStylePreset(copy, activate: false)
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

    /// 批量删除多个配方，并自动清理失活激活态与孤立配方文件。
    func deleteStylePresets(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let existingIDs = stylePresets.filter { ids.contains($0.id) }.map(\.id)
        for id in existingIDs {
            deleteStylePreset(id: id)
        }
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
            true
        case .favorites:
            preset.isFavorite
        case .withVibe:
            preset.hasVibeAttachments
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
}
