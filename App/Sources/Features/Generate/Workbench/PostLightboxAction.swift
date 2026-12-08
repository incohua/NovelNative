/// 关闭生成页全屏预览后衔接的下一级动作，避免同帧关闭全屏封面与弹出新面板冲突。
enum PostLightboxAction: Equatable {
    case openRefine
    case openEnhance
    case openInpaint
    case openSketchCanvas
    case generateVariations
}
