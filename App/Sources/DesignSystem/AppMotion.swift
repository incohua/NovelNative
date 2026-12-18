import SwiftUI

/// 全局连续性动画语义底座与减弱动态效果（Reduce Motion）150ms 淡入淡出降级工具。
///
/// 严格遵守静态几何豁免：严禁在窗口尺寸拖拽、横竖屏旋转或 SizeClass（`compact` ↔ `regular`）
/// 断点切换回调中使用本枚举提供的动画。
enum AppMotion {
    /// Reduce Motion 开启时的统一降级动画（移除位移与缩放，仅保留 150ms 淡入淡出）。
    static let reduceMotionFade: Animation = .easeOut(duration: 0.15)

    /// 快速弹性过渡（控件状态切换、轻表单显隐、列表项反馈）。
    static func snappy(reduceMotion: Bool, duration: Double = 0.24) -> Animation {
        reduceMotion ? reduceMotionFade : .snappy(duration: duration)
    }

    /// 平滑过渡（区块展开/收起、状态流转）。
    static func smooth(reduceMotion: Bool, duration: Double = 0.24) -> Animation {
        reduceMotion ? reduceMotionFade : .smooth(duration: duration)
    }

    /// 系统栏 / 悬浮工具栏（Chrome）显隐过渡。
    static func chrome(reduceMotion: Bool) -> Animation {
        reduceMotion ? reduceMotionFade : .smooth(duration: 0.22)
    }

    /// 按压微反馈动画（按钮/胶囊/标签芯片按压与弹回）。
    static func press(reduceMotion: Bool, duration: Double = 0.16) -> Animation {
        reduceMotion ? .easeOut(duration: min(duration, 0.14)) : .snappy(duration: duration)
    }

    /// 数值文本滚动过渡：开启 Reduce Motion 时降级为静态替换（`.identity`）。
    static func numericTransition(reduceMotion: Bool) -> ContentTransition {
        reduceMotion ? .identity : .numericText()
    }
}

/// 全局统一的按压微缩放 / 不透明度反馈按钮样式（自动响应系统 Reduce Motion）。
///
/// 对于已挂载 `.glassEffect(.regular.interactive())` 的按钮，应使用 `.opacityOnly`
/// 或交由系统液态玻璃自行处理缩放，避免叠加双重 `scaleEffect`。
struct AppPressButtonStyle: ButtonStyle {
    let pressedScale: CGFloat
    let pressedOpacity: Double
    let duration: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        pressedScale: CGFloat = 0.94,
        pressedOpacity: Double = 0.82,
        duration: Double = 0.16
    ) {
        self.pressedScale = pressedScale
        self.pressedOpacity = pressedOpacity
        self.duration = duration
    }

    static let chip = AppPressButtonStyle(pressedScale: 0.94, pressedOpacity: 0.82, duration: 0.16)
    static let pill = AppPressButtonStyle(pressedScale: 0.92, pressedOpacity: 0.82, duration: 0.16)
    static let compactControl = AppPressButtonStyle(pressedScale: 0.94, pressedOpacity: 0.8, duration: 0.14)
    static let opacityOnly = AppPressButtonStyle(pressedScale: 1.0, pressedOpacity: 0.72, duration: 0.14)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || pressedScale == 1.0 ? 1.0 : (configuration.isPressed ? pressedScale : 1.0))
            .opacity(configuration.isPressed ? pressedOpacity : 1.0)
            .animation(
                AppMotion.press(reduceMotion: reduceMotion, duration: duration),
                value: configuration.isPressed
            )
    }
}
