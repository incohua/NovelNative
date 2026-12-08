import Foundation

/// 提示词中的一个词条：`range` 是它在原文里的字符偏移区间（不含前后分隔符与空白）。
public struct PromptTagToken: Equatable, Sendable {
    public let range: Range<Int>
    /// 去掉权重包装后的词条文本（数值权重块内可含多个标签）。
    public let text: String
    public let emphasis: PromptEmphasis
    /// 是否被 `/*...*/` 包裹以临时禁用（编辑区保留，生图请求时自动剥离）。
    public let isDisabled: Bool

    public init(
        range: Range<Int>,
        text: String,
        emphasis: PromptEmphasis,
        isDisabled: Bool = false
    ) {
        self.range = range
        self.text = text
        self.emphasis = emphasis
        self.isDisabled = isDisabled
    }
}
