import Foundation
import NovelCore

/// AI 指令内置场景与预设分类的统一本地化文案与 SF Symbols 映射。
nonisolated enum AIPromptLabels {
    static func scenarioTitle(_ scenario: AIPromptScenario) -> String {
        switch scenario {
        case .generate:
            return String(localized: "生成提示词")
        case .refine:
            return String(localized: "修正与润色")
        case .simplify:
            return String(localized: "精简去重")
        case .img2Prompt:
            return String(localized: "看图反推")
        }
    }

    static func scenarioSymbol(_ scenario: AIPromptScenario) -> String {
        switch scenario {
        case .generate:
            return AppSymbols.sparkles
        case .refine:
            return AppSymbols.magicPrompt
        case .simplify:
            return AppSymbols.cut
        case .img2Prompt:
            return AppSymbols.img2Prompt
        }
    }

    static func presetKindTitle(_ kind: AIPromptPresetKind) -> String {
        switch kind {
        case .textTransform:
            return String(localized: "文本提示词")
        case .img2Prompt:
            return String(localized: "看图反推")
        }
    }

    static func presetKindSymbol(_ kind: AIPromptPresetKind) -> String {
        switch kind {
        case .textTransform:
            return AppSymbols.aiPrompts
        case .img2Prompt:
            return AppSymbols.img2Prompt
        }
    }
}
