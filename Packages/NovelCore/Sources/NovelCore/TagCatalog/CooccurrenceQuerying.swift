import Foundation

/// 共现图谱下一词预测查询协议。
public protocol CooccurrenceQuerying: Sendable {
    /// 根据提示词中已有的标签集合，预测最常一起出现的后续 Danbooru 标签，并可选附带中文释义。
    func predictRelatedTags(
        for existingTags: [String],
        catalog: (any TagCatalogQuerying)?,
        limit: Int
    ) async throws -> [TagSuggestion]
}
