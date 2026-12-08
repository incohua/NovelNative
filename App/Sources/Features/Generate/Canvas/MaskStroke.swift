import CoreGraphics

/// 单条归一化蒙版笔迹（坐标与线宽均按画布尺寸归一化至 `0...1`）。
nonisolated struct MaskStroke: Equatable, Sendable {
    var points: [CGPoint]
    var normalizedLineWidth: Double
    var isEraser: Bool

    init(points: [CGPoint], normalizedLineWidth: Double, isEraser: Bool = false) {
        self.points = points
        self.normalizedLineWidth = max(0.005, normalizedLineWidth)
        self.isEraser = isEraser
    }
}
