import Foundation
import NovelCore

/// 传入 `LocalUpscaleSheet` 的待放大图像上下文载荷。
nonisolated struct LocalUpscaleTarget: Identifiable, Sendable {
    let id: UUID
    let sourceData: Data
    let width: Int
    let height: Int
    let preferredOutputFormat: ImageOutputFormat

    init(
        id: UUID = UUID(),
        sourceData: Data,
        width: Int,
        height: Int,
        preferredOutputFormat: ImageOutputFormat
    ) {
        self.id = id
        self.sourceData = sourceData
        self.width = width
        self.height = height
        self.preferredOutputFormat = preferredOutputFormat
    }
}
