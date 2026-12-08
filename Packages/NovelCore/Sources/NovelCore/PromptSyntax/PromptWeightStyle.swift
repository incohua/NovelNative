import Foundation

/// 编辑权重时写入的语法，由当前模型决定。
public enum PromptWeightStyle: Equatable, Sendable {
    /// `{}` / `[]` 括号层数，所有模型可用。
    case brackets
    /// `1.2::tag::` 数值权重；`allowsNegative` 为 true 时允许负权重（V4.5 及以上）。
    case numeric(allowsNegative: Bool)

    /// 按模型选择语法：当前仅支持 V4.5 与 V5 系列，统一使用支持负权重的数值写法。
    public init(model: NovelImageModel) {
        _ = model
        self = .numeric(allowsNegative: true)
    }
}
