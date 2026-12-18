import Foundation

/// 设置页二级导航目标，用于从设置页单源分栏或其他页面直达 AI 模型、翻译引擎、词库预测与关于页。
enum SettingsDestination: Hashable, Identifiable {
    case llmSettings
    case aiPromptSettings
    case translationSettings
    case catalogSettings
    case localUpscaleModels
    case about

    var id: Self { self }
}
