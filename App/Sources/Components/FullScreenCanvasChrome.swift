import SwiftUI

/// 全屏图像创作画布（局部重绘 / 区域遮罩 / 涂鸦与扩图）的统一沉浸式暗色视觉外壳与共享底部工具舱组件。
///
/// 严格对齐 Apple HIG（`dark-mode.md` / `toolbars.md` / `liquid-glass.md`）与 `ios26-pitfalls.md §1`：
/// - 整页强制 `.environment(\.colorScheme, .dark)` 与纯黑舞台底，彻底消除浅色模式下亮白棋盘格淹没笔触与画布闪白割裂；
/// - 统一禁用 iOS 26 顶底滚动边缘暗带（`_UIScrollPocket`）；
/// - 画布容器统一 `16pt` 连续圆角 + `.white.opacity(0.22)` 描边；
/// - 底部功能控制舱统一 `24pt` 连续圆角 Liquid Glass。
enum FullScreenCanvasChrome {
    /// 蒙版半透明高对比着色（在亮图、暗图与暗色棋盘格上均保持清晰辨识度）。
    static let maskTintColor = Color.accentColor
    static let maskOverlayOpacity = 0.42
    static let canvasCornerRadius: CGFloat = 16
    static let toolPodCornerRadius: CGFloat = 24
    /// 暗色沉浸环境下新建空白涂鸦画纸的柔和微灰白底（遵循 HIG `dark-mode.md` 柔化纯白防刺眼）。
    static let blankSketchPaperColor = Color(white: 0.92)

    /// 全屏暗色创作画布统一导航容器：将 inline 标题、透明顶栏与滚动边缘暗带禁用挂载在 `NavigationStack` 内部根视图上。
    struct NavigationContainer<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            NavigationStack {
                content()
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbarColorScheme(.dark, for: .navigationBar)
                    .toolbarBackgroundVisibility(.hidden, for: .navigationBar, .bottomBar)
                    .scrollEdgeEffectHidden(true, for: .all)
            }
            .environment(\.colorScheme, .dark)
            .presentationDragIndicator(.hidden)
            .interactiveDismissDisabled(true)
        }
    }

    struct FrameModifier: ViewModifier {
        func body(content: Content) -> some View {
            content
                .clipShape(.rect(cornerRadius: FullScreenCanvasChrome.canvasCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: FullScreenCanvasChrome.canvasCornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                        .allowsHitTesting(false)
                }
        }
    }

    /// 底部悬浮 Liquid Glass 工具舱（统一 `24pt` 连续圆角与 `12pt` 内边距）。
    struct ToolPod<Content: View>: View {
        @ViewBuilder let content: () -> Content

        var body: some View {
            VStack(spacing: 12) {
                content()
            }
            .padding(12)
            .glassEffect(
                .regular, in: .rect(cornerRadius: FullScreenCanvasChrome.toolPodCornerRadius, style: .continuous)
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
            .environment(\.colorScheme, .dark)
        }
    }

    /// 统一的撤销 / 重做紧凑按钮对（带精确禁用态与舒适命中热区）。
    struct UndoRedoActions: View {
        let canUndo: Bool
        let canRedo: Bool
        let onUndo: () -> Void
        let onRedo: () -> Void

        var body: some View {
            HStack(spacing: 4) {
                Button("撤销", systemImage: AppSymbols.undo, action: onUndo)
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canUndo ? Color.white : Color.white.opacity(0.32))
                    .frame(width: 34, height: 32)
                    .background(.white.opacity(0.12), in: .capsule)
                    .contentShape(Rectangle().inset(by: -5))
                    .buttonStyle(.plain)
                    .disabled(!canUndo)

                Button("重做", systemImage: AppSymbols.redo, action: onRedo)
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(canRedo ? Color.white : Color.white.opacity(0.32))
                    .frame(width: 34, height: 32)
                    .background(.white.opacity(0.12), in: .capsule)
                    .contentShape(Rectangle().inset(by: -5))
                    .buttonStyle(.plain)
                    .disabled(!canRedo)
            }
        }
    }

    /// 统一的笔刷粗细调节滑杆行（系统原生 `Slider` 沿用全局强调色，两端使用系统 SF Symbol 圆点指示粗细）。
    struct BrushSizeSlider: View {
        @Binding var value: Double
        let range: ClosedRange<Double>

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: AppSymbols.sizeTierLarge)
                    .font(.system(size: 7))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Slider(value: $value, in: range)
                    .accessibilityLabel("画笔粗细")

                Image(systemName: AppSymbols.sizeTierLarge)
                    .font(.system(size: 16))
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
        }
    }
}

extension View {
    /// 挂载全屏创作画布统一的 `16pt` 连续圆角裁剪与 `0.22` 白描边。
    func fullScreenCanvasFrame() -> some View {
        modifier(FullScreenCanvasChrome.FrameModifier())
    }
}
