import Foundation

/// 多引擎翻译编排器返回的规范结果（含英文译文与命中的实际引擎）。
public struct PromptTranslationResult: Equatable, Hashable, Sendable {
    public let englishText: String
    public let engine: TranslationEngineKind

    public init(englishText: String, engine: TranslationEngineKind) {
        self.englishText = englishText
        self.engine = engine
    }
}
