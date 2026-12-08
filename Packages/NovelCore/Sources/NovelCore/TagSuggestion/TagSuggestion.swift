import Foundation

/// 标签自动补全条目，兼容官方英文/日文联想、本地 Danbooru 中英词典以及共现下一词预测。
public struct TagSuggestion: Equatable, Hashable, Sendable {
    /// 展示并插入提示词的主标签文本（英文模式与本地词典为标准英文标签，官方日文模式为日文标签）。
    public var tag: String
    /// 对应的英文标签（官方日文接口额外提供）。
    public var englishTag: String?
    /// 语料热度/权重计数（英文为 `count`，日文为 `power`，共现为加权共现分）。
    public var count: Int
    /// 匹配置信度（英文接口提供）。
    public var confidence: Double?
    /// 简体中文释义（本地 Danbooru 词库提供）。
    public var localizedTranslation: String?
    /// 命中的别名（当通过别名归并命中主词时提供）。
    public var matchedAlias: String?
    /// Danbooru 标签分类（通用/画师/版权/角色/元标签）。
    public var category: DanbooruTagCategory?
    /// 候选来源（本地词典/共现预测/官方在线接口/机器翻译）。
    public var source: TagSuggestionSource
    /// 当 `source == .machineTranslation` 时命中的翻译引擎标识。
    public var translationEngine: TranslationEngineKind?

    public init(
        tag: String,
        englishTag: String? = nil,
        count: Int,
        confidence: Double? = nil,
        localizedTranslation: String? = nil,
        matchedAlias: String? = nil,
        category: DanbooruTagCategory? = nil,
        source: TagSuggestionSource = .remoteOfficial,
        translationEngine: TranslationEngineKind? = nil
    ) {
        self.tag = tag
        self.englishTag = englishTag
        self.count = count
        self.confidence = confidence
        self.localizedTranslation = localizedTranslation
        self.matchedAlias = matchedAlias
        self.category = category
        self.source = source
        self.translationEngine = translationEngine
    }

    /// 实际插入提示词的标准英文标签文本（画师分类自动补全 `artist:` 前缀且避免重复前缀）。
    public var insertionTag: String {
        let base = (englishTag ?? tag).trimmingCharacters(in: .whitespacesAndNewlines)
        guard category == .artist else { return base }
        return Self.formatArtistTag(base)
    }

    /// 规范化画师标签为 `artist:<name>`（大小写不敏感去重并移除冒号后多余空白）。
    public static func formatArtistTag(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var body = trimmed
        while body.lowercased().hasPrefix("artist:") {
            body = String(body.dropFirst("artist:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !body.isEmpty else { return "" }
        return "artist:\(body)"
    }
}
