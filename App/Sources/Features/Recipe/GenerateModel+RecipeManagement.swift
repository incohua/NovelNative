import Foundation
import NovelCore

/// 配方收藏、归档、复制、删除、排序及筛选/标签反查管理扩展（薄委托至独立子域 `recipes: RecipeLibraryModel`）。
extension GenerateModel {
    /// 切换单个配方的收藏状态，不影响当前已激活的套用状态。
    func toggleFavoriteStylePreset(id: UUID) {
        recipes.toggleFavoriteStylePreset(id: id)
    }

    /// 切换单个配方的归档状态；归档正在激活的配方时同步取消套用。
    func toggleArchiveStylePreset(id: UUID) {
        recipes.toggleArchiveStylePreset(id: id)
    }

    /// 设置单个配方的归档状态；归档正在激活的配方时同步取消套用。
    func setArchiveStylePreset(id: UUID, isArchived: Bool) {
        recipes.setArchiveStylePreset(id: id, isArchived: isArchived)
    }

    /// 是否存在至少一个已归档配方。
    var hasArchivedStylePresets: Bool {
        recipes.hasArchivedStylePresets
    }

    /// 批量设置指定配方的收藏状态。
    func setFavoriteStylePresets(ids: Set<UUID>, isFavorite: Bool) {
        recipes.setFavoriteStylePresets(ids: ids, isFavorite: isFavorite)
    }

    /// 批量切换收藏：若所选配方已全部收藏则统一取消，否则全部设为收藏。
    func toggleFavoriteStylePresets(ids: Set<UUID>) {
        recipes.toggleFavoriteStylePresets(ids: ids)
    }

    /// 判断所选有效配方是否全部处于已收藏状态。
    func areAllStylePresetsFavorited(ids: Set<UUID>) -> Bool {
        recipes.areAllStylePresetsFavorited(ids: ids)
    }

    /// 编辑并保存配方草稿时保留既有收藏与归档状态（`StylePresetDraft` 不携带收藏/归档标记）。
    @discardableResult
    func saveStylePresetPreservingFavorite(
        draft: StylePresetDraft,
        activate: Bool? = nil
    ) -> StylePreset? {
        guard let saved = recipes.saveStylePresetPreservingFavorite(draft: draft) else {
            return nil
        }
        let shouldActivate = (activate ?? draft.activateAfterSave) && !saved.isArchived
        if shouldActivate {
            selectStylePreset(saved.id)
        }
        return saved
    }

    /// 基于既有配方创建独立副本（新 UUID、防重名后缀与独立附件 ID，共享已落盘图片引用）。
    @discardableResult
    func duplicateStylePreset(id: UUID) -> StylePreset? {
        recipes.duplicateStylePreset(id: id)
    }

    /// 批量创建选中配方的副本，保持原有相对顺序插入顶部。
    @discardableResult
    func duplicateStylePresets(ids: Set<UUID>) -> [StylePreset] {
        recipes.duplicateStylePresets(ids: ids)
    }

    /// 批量删除多个配方，并自动清理失活激活态与孤立配方文件。
    func deleteStylePresets(ids: Set<UUID>) {
        recipes.deleteStylePresets(ids: ids)
    }

    /// 按当前可见顺序（默认回退存储顺序）为选中的配方构造批量 PNG 分享卡导出项。
    func shareItemsForStylePresets(
        ids: Set<UUID>,
        orderedBy visiblePresets: [StylePreset]? = nil
    ) -> [RecipeCardShareItem] {
        recipes.shareItemsForStylePresets(ids: ids, orderedBy: visiblePresets)
    }

    /// 异步通过离线词库将中文/前缀关键词反查为规范英文标签集合，供配方提示词匹配复用。
    func searchRecipeCatalogEnglishTags(for query: String, limit: Int = 24) async -> Set<String> {
        await recipes.searchRecipeCatalogEnglishTags(for: query, limit: limit)
    }

    /// 按筛选条件、搜索词（含词库反查英文标签）及排序方向返回当前可见配方列表。
    func filteredStylePresets(
        filter: RecipeFilter = .all,
        sortOrder: RecipeSortOrder = .custom,
        searchText: String = "",
        matchedCatalogEnglishTags: Set<String> = [],
        prioritizeFavorites: Bool = false
    ) -> [StylePreset] {
        recipes.filteredStylePresets(
            filter: filter,
            sortOrder: sortOrder,
            searchText: searchText,
            matchedCatalogEnglishTags: matchedCatalogEnglishTags,
            prioritizeFavorites: prioritizeFavorites
        )
    }
}
