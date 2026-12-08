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

    /// 数值文本滚动过渡：开启 Reduce Motion 时降级为静态替换（`.identity`）。
    static func numericTransition(reduceMotion: Bool) -> ContentTransition {
        reduceMotion ? .identity : .numericText()
    }
}
