import Foundation
import NovelCore

/// 单次成图发射至图库或外部订阅者的不可变值载荷：
/// 精确绑定成图数组、请求参数、配方归属快照与解析像素尺寸，彻底消除跨回调双层可选侧信道。
nonisolated struct ProducedArtworkEmission: Sendable {
    let images: [GeneratedImage]
    let usedParams: ImageGenerationParams
    let stylePresetID: UUID?
    let stylePresetName: String?
    let stylePresetPrompt: String?
    let resolvedDimensions: [(width: Int, height: Int)]?

    init(
        images: [GeneratedImage],
        usedParams: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String? = nil,
        resolvedDimensions: [(width: Int, height: Int)]? = nil
    ) {
        self.images = images
        self.usedParams = usedParams
        self.stylePresetID = stylePresetID
        self.stylePresetName = stylePresetName
        self.stylePresetPrompt = stylePresetPrompt
        self.resolvedDimensions = resolvedDimensions
    }
}
