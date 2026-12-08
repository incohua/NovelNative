import Foundation

/// AI 看图反推经本地 `TagCatalog` 二次校准后的单条候选标签。
public struct Img2PromptTagCandidate: Identifiable, Equatable, Hashable, Sendable {
    /// 该候选词与本地 Danbooru 词库的匹配校准状态。
    public enum MatchStatus: Equatable, Hashable, Sendable {
        /// 精确命中 Danbooru 官方主词。
        case exact
        /// 命中社区别名并自动归一化为官方主词（记录原始别名词条）。
        case aliasNormalized(originalTag: String)
        /// 未在本地词库命中（自由短语、自然语言描述或生僻词，完整保留由用户自行取舍）。
        case unmatched
    }

    public let id: UUID
    /// 最终用于写入提示词的规范英文词条（含可选保留的 `artist:` 前缀）。
    public let displayTag: String
    /// 去重与查词库用的下划线小写规范键。
    public let canonicalKey: String
    /// 匹配自本地词库的简体中文释义（未命中译文时为 `nil`）。
    public let localizedTranslation: String?
    public let category: DanbooruTagCategory?
    public let matchStatus: MatchStatus

    public init(
        id: UUID = UUID(),
        displayTag: String,
        canonicalKey: String,
        localizedTranslation: String? = nil,
        category: DanbooruTagCategory? = nil,
        matchStatus: MatchStatus
    ) {
        self.id = id
        self.displayTag = displayTag
        self.canonicalKey = canonicalKey
        self.localizedTranslation = localizedTranslation
        self.category = category
        self.matchStatus = matchStatus
    }

    /// 是否已命中本地 Danbooru 词库（含精确主词与别名归一化）。
    public var isCatalogMatched: Bool {
        switch matchStatus {
        case .exact, .aliasNormalized:
            return true
        case .unmatched:
            return false
        }
    }
}
