import Foundation

/// 本地 Danbooru 中英词库检索与批量释义查表协议。
public protocol TagCatalogQuerying: Sendable {
    /// 根据英文前缀、别名或简繁体中文关键词检索匹配的标准 Danbooru 标签。
    func searchTags(prefix: String, limit: Int) async throws -> [TagSuggestion]

    /// 带可选分类过滤的本地标签检索。
    func searchTags(prefix: String, category: DanbooruTagCategory?, limit: Int) async throws -> [TagSuggestion]

    /// 批量查询一组英文标签对应的简体中文释义（返回键为标准化后的下划线小写标签名）。
    func lookupTranslations(for tags: [String]) async -> [String: String]

    /// 批量查询一组英文标签对应的全局热度计数（供共现预测计算 Jaccard 相似度）。
    func lookupPostCounts(for tags: [String]) async -> [String: Int]

    /// 批量将输入标签归一化解析为 Danbooru 主词（返回键为标准化后的下划线小写输入键，优先主词匹配，次之别名表归一化）。
    func resolveCanonicalTags(for tags: [String]) async -> [String: CanonicalTagMatch]
}

extension TagCatalogQuerying {
    public func searchTags(
        prefix: String,
        category: DanbooruTagCategory?,
        limit: Int
    ) async throws -> [TagSuggestion] {
        let items = try await searchTags(prefix: prefix, limit: limit)
        guard let category else { return items }
        return items.filter { $0.category == category }
    }

    public func lookupPostCounts(for tags: [String]) async -> [String: Int] {
        [:]
    }

    public func resolveCanonicalTags(for tags: [String]) async -> [String: CanonicalTagMatch] {
        [:]
    }
}
