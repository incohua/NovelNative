import UniformTypeIdentifiers

/// 官方 `.naiv4vibe` 与 `.naiv4vibebundle` 文件类型常量（与 `App/Resources/Info.plist` 导入类型声明保持一致）。
nonisolated enum NovelUTTypes {
    static let vibe = UTType(importedAs: "net.novelai.vibe", conformingTo: .json)
    static let vibeBundle = UTType(importedAs: "net.novelai.vibe-bundle", conformingTo: .json)

    /// 参考图与配方编辑器中导入 Vibe 文件时允许的文件类型集合。
    static let vibeImportTypes: [UTType] = [
        vibe,
        vibeBundle,
        .json,
        .png,
        .data,
    ]

    /// 精准参考面板中导入官方 `reference_images.zip` 时允许的文件类型集合。
    static let preciseReferenceImportTypes: [UTType] = [
        .zip,
        .archive,
        .data,
    ]

    /// 配方主页统一导入入口允许的文件类型集合（兼容 PNG 配方分享卡、官方 Vibe 文件与 NovelAI 原图）。
    static let recipeImportTypes: [UTType] = [
        .png,
        .webP,
        .image,
        vibe,
        vibeBundle,
        .json,
        .data,
    ]
}
