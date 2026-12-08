import Foundation

/// 自定义 AI 指令预设的适用场景类别。
public enum AIPromptPresetKind: String, CaseIterable, Codable, Hashable, Sendable {
    /// 文本提示词生成、润色与风格改写（出现在提示词编辑器魔法菜单）。
    case textTransform
    /// 看图反推提示词模板（出现在看图反推确认面板）。
    case img2Prompt
}
