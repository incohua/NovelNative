import Foundation

/// 归一化画布坐标（范围 `0.0...1.0`，`(0.5, 0.5)` 为画布中心），用于 V4+ 多角色定位。
public struct PromptCoordinates: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    /// 画布中心默认位置 `(0.5, 0.5)`。
    public static let center = PromptCoordinates(x: 0.5, y: 0.5)

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }

    /// 按 5×5 网格索引（行列范围 `0...4`）生成对应中心坐标（`0.1 / 0.3 / 0.5 / 0.7 / 0.9`）。
    public static func grid(column: Int, row: Int) -> PromptCoordinates {
        let clampedCol = min(max(column, 0), 4)
        let clampedRow = min(max(row, 0), 4)
        let x = 0.1 + Double(clampedCol) * 0.2
        let y = 0.1 + Double(clampedRow) * 0.2
        return PromptCoordinates(x: x, y: y)
    }
}
