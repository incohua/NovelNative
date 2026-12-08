import Foundation

/// 公开 Danbooru 在线补全与相关标签预测接口（对齐 Aaalice `DanbooruCompletionSource`）。
public protocol DanbooruOnlineTagQuerying: Sendable {
    /// 通过 Danbooru `/tags.json` 检索匹配标签（支持词中子串 `*token*` 与分类过滤）。
    func searchTags(
        query: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async -> [TagSuggestion]

    /// 通过 Danbooru `/related_tag.json?order=jaccard` 预测与指定标签高共现的相关标签。
    func relatedTags(for tag: String, limit: Int) async -> [TagSuggestion]
}
