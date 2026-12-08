import Foundation

/// 单个词条上的权重标记。
public enum PromptEmphasis: Equatable, Sendable {
    /// 没有权重包装。
    case none
    /// 括号写法：正数为 `{}` 层数，负数为 `[]` 层数。
    case brackets(Int)
    /// 数值写法 `1.2::tag::`。
    case numeric(Decimal)
}
