import Foundation
import NovelCore

/// 本地图像放大引擎执行结果（含最终图像字节、精确输出尺寸与格式）。
nonisolated struct LocalUpscaleOutput: Sendable {
    let imageData: Data
    let width: Int
    let height: Int
    let format: ImageOutputFormat
}

/// 本地 Core ML 超分引擎协议（便于预览与单测显式注入桩实现）。
nonisolated protocol LocalUpscalerExecuting: Sendable {
    func maxOutputPixels() -> Int
    func maxOutputEdge() -> Int

    func upscale(
        imageData: Data,
        preset: LocalUpscalePreset,
        scale: LocalUpscaleScale,
        denoiseLevel: LocalUpscaleDenoiseLevel,
        outputFormat: ImageOutputFormat,
        onProgress: @escaping @Sendable (LocalUpscaleStage, Double) -> Void
    ) async throws(LocalUpscaleError) -> LocalUpscaleOutput

    func invalidateCompiledCache(for id: LocalUpscalerModelID) async
}
