import NovelCore

/// 配方编辑页共用依赖上下文：收口图库存储、配方媒体存储、标签词库与 AI 模型配置，
/// 避免 `RootView`、`RecipeView`、`StylePresetPickerSheet` 重复展开十余项装配参数。
@MainActor
struct StylePresetEditorContext {
    let imageFiles: any GalleryImageFileStore
    let recipeImageFiles: any GalleryImageFileStore
    let tagCatalog: any TagCatalogQuerying
    let llmSettings: LLMSettingsModel
}
