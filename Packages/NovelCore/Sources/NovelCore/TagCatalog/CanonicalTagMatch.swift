import Foundation

/// 本地 Danbooru 词库批量规范化查询的命中结果（支持精确主词与别名归一化）。
public struct CanonicalTagMatch: Equatable, Sendable {
    /// 数据库主词键（下划线小写，如 `serafuku` / `long_hair`）。
    public let canonicalKey: String
    /// NovelAI 推荐的展示标签写法（空格形式，如 `long hair`，保留颜文字）。
    public let displayTag: String
    public let category: DanbooruTagCategory
    public let postCount: Int
    /// 若通过社区别名表命中，记录命中的原始别名（空格化或原样）；精确主词命中时为 `nil`。
    public let matchedAlias: String?

    public init(
        canonicalKey: String,
        displayTag: String,
        category: DanbooruTagCategory,
        postCount: Int,
        matchedAlias: String? = nil
    ) {
        self.canonicalKey = canonicalKey
        self.displayTag = displayTag
        self.category = category
        self.postCount = postCount
        self.matchedAlias = matchedAlias
    }
}
