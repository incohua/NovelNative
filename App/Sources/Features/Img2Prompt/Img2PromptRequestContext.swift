import Foundation

/// 看图反推请求上下文：承载待反推图片字节、发起入口与目标正向提示词状态。
struct Img2PromptRequestContext: Identifiable, Sendable {
    enum Origin: Equatable, Sendable {
        case generate
        case recipeEditor
        case gallery
    }

    let id: UUID
    let sourceImageData: Data
    let origin: Origin
    let hasExistingPositivePrompt: Bool
    /// 为 `true` 表示 `sourceImageData` 已在后台按 `Img2PromptModel.maxImagePixelDimension` 规整，面板启动时无需重复转码。
    let isPreNormalized: Bool

    init(
        id: UUID = UUID(),
        sourceImageData: Data,
        origin: Origin,
        hasExistingPositivePrompt: Bool,
        isPreNormalized: Bool = false
    ) {
        self.id = id
        self.sourceImageData = sourceImageData
        self.origin = origin
        self.hasExistingPositivePrompt = hasExistingPositivePrompt
        self.isPreNormalized = isPreNormalized
    }
}

/// 看图反推确认面板关闭后交由宿主执行的后续动作（经 `onDismiss` 延迟路由，防 Sheet 叠加冲突）。
enum Img2PromptSheetOutcome: Equatable, Sendable {
    case applyPrompt(String, replace: Bool)
    case saveAsRecipe(tags: [String], coverImageData: Data)
    case openLLMSettings
    case openAIPromptSettings
}
