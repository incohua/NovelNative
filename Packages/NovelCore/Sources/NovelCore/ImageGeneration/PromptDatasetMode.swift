import Foundation

/// 提示词数据集模式（对应 NovelAI 官方面板的数据集切换前缀，在请求层自动前置，不污染用户输入）。
public enum PromptDatasetMode: String, Codable, CaseIterable, Hashable, Sendable {
    /// 默认 Anime 数据集（不附加前缀）。
    case standard = "default"
    /// Furry / Kemono 数据集（在基础提示词最前拼接 `fur dataset, `）。
    case furry
    /// 纯风景 / 静物 / 动物摄影数据集（在基础提示词最前拼接 `background dataset, `）。
    case background

    /// 对应官方基础提示词前缀（不含尾部空格）；默认模式返回 `nil`。
    public var promptPrefix: String? {
        switch self {
        case .standard:
            return nil
        case .furry:
            return "fur dataset,"
        case .background:
            return "background dataset,"
        }
    }

    /// 检测基础提示词开头是否已包含当前模式对应的官方数据集标签（忽略大小写与尾部逗号）。
    public func matchesLeadingTag(in trimmedPrompt: String) -> Bool {
        let lower = trimmedPrompt.lowercased()
        switch self {
        case .standard:
            return false
        case .furry:
            return lower == "fur dataset" || lower.hasPrefix("fur dataset,") || lower.hasPrefix("fur dataset ")
        case .background:
            return lower == "background dataset"
                || lower.hasPrefix("background dataset,")
                || lower.hasPrefix("background dataset ")
        }
    }

    /// 判断目标模型是否支持该数据集模式。
    public func isSupported(by model: NovelImageModel) -> Bool {
        switch self {
        case .standard:
            return true
        case .furry:
            return model.supportsFurryMode
        case .background:
            return model.supportsBackgroundDatasetMode
        }
    }
}
