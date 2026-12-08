import Foundation

/// 快速中译英支持的翻译引擎种类。
public enum TranslationEngineKind: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// iOS 26 系统原生端侧离线翻译框架。
    case apple
    /// 微软 Edge / Bing 轻量翻译接口。
    case bing
    /// Google 轻量翻译接口。
    case google
    /// 百度翻译开放平台（官方 AppID + 钥匙串密钥）。
    case baidu
    /// 复用已配置的 OpenAI 兼容 AI 大模型翻译。
    case llm

    public var id: String { rawValue }

    /// 自动降级时的默认速度与可用性优先级顺序。
    public static let defaultFallbackPriority: [TranslationEngineKind] = [
        .apple,
        .bing,
        .baidu,
        .google,
        .llm,
    ]
}
