import Foundation
import NovelCore

/// 翻译引擎的本地化显示名与胶囊短标签。
enum TranslationEngineLabels {
    static func title(for kind: TranslationEngineKind) -> String {
        switch kind {
        case .apple:
            return String(localized: "Apple 离线翻译")
        case .bing:
            return String(localized: "Bing 翻译")
        case .google:
            return String(localized: "Google 翻译")
        case .baidu:
            return String(localized: "百度翻译")
        case .llm:
            return String(localized: "AI 大模型")
        }
    }

    static func shortBadge(for kind: TranslationEngineKind) -> String {
        switch kind {
        case .apple:
            return "Apple"
        case .bing:
            return "Bing"
        case .google:
            return "Google"
        case .baidu:
            return String(localized: "百度")
        case .llm:
            return "AI"
        }
    }
}
