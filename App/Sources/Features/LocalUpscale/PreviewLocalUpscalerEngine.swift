#if DEBUG
    import Foundation
    import NovelCore

    /// 预览与单元测试专用的轻量本地超分引擎桩（仅在 DEBUG 编译期可见）。
    actor PreviewLocalUpscalerEngine: LocalUpscalerExecuting {
        private let simulatedMaxPixels: Int
        private let simulatedMaxEdge: Int
        private let shouldFailWith: LocalUpscaleError?

        init(
            maxPixels: Int = 36_000_000,
            maxEdge: Int = 8_192,
            shouldFailWith: LocalUpscaleError? = nil
        ) {
            self.simulatedMaxPixels = maxPixels
            self.simulatedMaxEdge = maxEdge
            self.shouldFailWith = shouldFailWith
        }

        nonisolated func maxOutputPixels() -> Int {
            simulatedMaxPixels
        }

        nonisolated func maxOutputEdge() -> Int {
            simulatedMaxEdge
        }

        func invalidateCompiledCache(for id: LocalUpscalerModelID) async {}

        func upscale(
            imageData: Data,
            preset: LocalUpscalePreset,
            scale: LocalUpscaleScale,
            denoiseLevel: LocalUpscaleDenoiseLevel,
            outputFormat: ImageOutputFormat,
            onProgress: @escaping @Sendable (LocalUpscaleStage, Double) -> Void
        ) async throws(LocalUpscaleError) -> LocalUpscaleOutput {
            if let shouldFailWith {
                throw shouldFailWith
            }
            let decoded = try LocalUpscalerTileProcessor.decodeNormalizedRGBA(from: imageData)
            let targetW = decoded.width * scale.rawValue
            let targetH = decoded.height * scale.rawValue
            guard targetW <= maxOutputEdge(),
                targetH <= maxOutputEdge(),
                targetW * targetH <= maxOutputPixels()
            else {
                throw .exceedsDeviceLimit(maxPixels: maxOutputPixels())
            }

            if denoiseLevel != .off {
                onProgress(.denoising, 0.5)
                onProgress(.denoising, 1.0)
            }
            onProgress(.upscaling, 0.5)
            var scaled = try LocalUpscalerTileProcessor.resampleRGBA8(
                decoded.rgba,
                sourceWidth: decoded.width,
                sourceHeight: decoded.height,
                targetWidth: targetW,
                targetHeight: targetH
            )
            onProgress(.upscaling, 1.0)
            onProgress(.encoding, 0.5)
            let result = try LocalUpscalerTileProcessor.encodeImage(
                rgba: &scaled,
                width: targetW,
                height: targetH,
                hasAlpha: decoded.alphaPlane != nil,
                preferredFormat: outputFormat,
                originalSourceData: imageData
            )
            onProgress(.encoding, 1.0)
            return result
        }
    }
#endif
