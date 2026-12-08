import Foundation
import NovelCore

/// 提示词编辑栏魔法工具统一执行请求：涵盖内置动作、自定义预设与编辑时临时自然语言指令。
nonisolated enum AIPromptExecutionRequest: Equatable, Sendable {
    case builtIn(LLMPromptAction)
    case preset(AIPromptPreset)
    case customInstruction(String)

    /// 临时自定义指令允许空提示词直接生成；内置动作与自定义预设需要已有提示词作为输入。
    var requiresNonEmptyPrompt: Bool {
        switch self {
        case .builtIn, .preset:
            return true
        case .customInstruction:
            return false
        }
    }
}
