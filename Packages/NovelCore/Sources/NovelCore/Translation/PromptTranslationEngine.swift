import Foundation

/// 单一中译英快速翻译引擎协议。
public protocol PromptTranslationEngine: Sendable {
    var kind: TranslationEngineKind { get }

    /// 将中文视觉词条或短语翻译为英文提示词标签。
    func translateChineseToEnglish(_ text: String) async throws(TranslationError) -> String
}
