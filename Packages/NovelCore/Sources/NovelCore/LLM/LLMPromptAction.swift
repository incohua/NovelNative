import Foundation

/// 提示词编辑栏魔法按钮支持的大模型提示词动作。
public enum LLMPromptAction: String, CaseIterable, Codable, Hashable, Sendable {
    /// 根据中文画面描述或简短关键词生成规范的 NovelAI / Danbooru 英文提示词。
    case generate
    /// 保留原意，修正混杂中英文、语法与权重括号并润色光影与细节标签。
    case refine
    /// 去除语义冲突与重复冗余词条，输出紧凑规范的标签串。
    case simplify

    /// 映射到全局内置场景枚举，与自定义指令覆写系统保持单一真相源。
    public var scenario: AIPromptScenario {
        switch self {
        case .generate:
            return .generate
        case .refine:
            return .refine
        case .simplify:
            return .simplify
        }
    }

    /// 返回针对 NovelAI V4/V4.5/V5 Danbooru 标签风格的内置默认 System Prompt。
    public func defaultSystemPrompt(isNegative: Bool) -> String {
        scenario.defaultSystemPrompt(isNegative: isNegative)
    }

    /// 中译英标签快速翻译专用 System Prompt。
    public static let translationSystemPrompt = """
        You are a Danbooru and NovelAI anime illustration tag translator.
        Translate the user's Chinese visual term or short phrase into the single most canonical English \
        Danbooru/NovelAI tag (or short comma-free English tag phrase).
        Output ONLY the English tag in lowercase with spaces instead of underscores. No explanations, no quotes, no markdown.
        """
}
