/// 整包单源面板的呈现模式：
/// - `.sheet`：作为独立模态 Sheet（自带 `NavigationStack`、关闭钮与半屏/Form 尺寸）。
/// - `.embedded`：直接嵌入 iPad 宽屏常驻编辑栏或右侧检查器，完整保留全部业务逻辑与生命周期。
nonisolated enum PanelPresentationMode: Equatable, Sendable {
    case sheet
    case embedded
}
