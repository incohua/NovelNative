import CoreML
import CoreVideo
import Foundation
import NovelCore

/// 基于 Core ML 的本地离线分块图像超分引擎（`actor` 后台串行执行，推理后立即释放 `MLModel` 避免常驻内存）。
actor LocalUpscalerEngine: LocalUpscalerExecuting {
    private let modelStore: any LocalUpscalerModelManaging
    private let compiledDirectoryURL: URL

    init(
        modelStore: any LocalUpscalerModelManaging,
        compiledDirectoryURL: URL = URL.applicationSupportDirectory.appending(
            path: "NovelNative/UpscaleModels/compiled",
            directoryHint: .isDirectory
        )
    ) {
        self.modelStore = modelStore
        self.compiledDirectoryURL = compiledDirectoryURL
    }

    nonisolated func maxOutputPixels() -> Int {
        LocalUpscalerTileProcessor.maxOutputPixels()
    }

    nonisolated func maxOutputEdge() -> Int {
        LocalUpscalerTileProcessor.maxOutputEdgeLimit
    }

    func invalidateCompiledCache(for id: LocalUpscalerModelID) async {
        let url = compiledModelURL(for: id)
        try? FileManager.default.removeItem(at: url)
    }

    func upscale(
        imageData: Data,
        preset: LocalUpscalePreset,
        scale: LocalUpscaleScale,
        denoiseLevel: LocalUpscaleDenoiseLevel,
        outputFormat: ImageOutputFormat,
        onProgress: @escaping @Sendable (LocalUpscaleStage, Double) -> Void
    ) async throws(LocalUpscaleError) -> LocalUpscaleOutput {
        try checkCancelled()

        var decoded: LocalUpscalerTileProcessor.DecodedImage? = try LocalUpscalerTileProcessor.decodeNormalizedRGBA(
            from: imageData
        )
        guard let initialDecoded = decoded else {
            throw .invalidSourceImage
        }
        let sourceWidth = initialDecoded.width
        let sourceHeight = initialDecoded.height
        let targetWidth = sourceWidth * scale.rawValue
        let targetHeight = sourceHeight * scale.rawValue

        let pixelLimit = maxOutputPixels()
        guard targetWidth <= maxOutputEdge(),
            targetHeight <= maxOutputEdge(),
            targetWidth * targetHeight <= pixelLimit
        else {
            throw .exceedsDeviceLimit(maxPixels: pixelLimit)
        }

        let upscalerID = preset.resolvedModelID(for: scale)
        let upscalerSpec = modelStore.spec(for: upscalerID)
        var alphaPlane = initialDecoded.alphaPlane
        var workingRGBA = initialDecoded.rgba
        decoded = nil

        // 阶段 1（可选）：前置 1x-FBCNN 去噪（单模型动态传 quality_factor）
        if let qf = denoiseLevel.fbcnnQualityFactor {
            let denoiserSpec = modelStore.spec(for: .fbcnnDenoise1x)
            onProgress(.denoising, 0)
            let denoised = try await runTiledPass(
                rgba: workingRGBA,
                width: sourceWidth,
                height: sourceHeight,
                spec: denoiserSpec,
                outputScale: denoiserSpec.nativeScale,
                qualityFactor: qf,
                stage: .denoising,
                onProgress: onProgress
            )
            workingRGBA = denoised
        }

        try checkCancelled()

        // 阶段 2：主超分模型（Reflect 镜像补边 + Crop Core 中心裁切；原生 4x 选 2x 时按 Tile 流式下采样，杜绝 4x 全图 OOM 尖峰）
        onProgress(.upscaling, 0)
        let outputScale = min(upscalerSpec.nativeScale, scale.rawValue)
        var upscaledRGBA = try await runTiledPass(
            rgba: workingRGBA,
            width: sourceWidth,
            height: sourceHeight,
            spec: upscalerSpec,
            outputScale: outputScale,
            qualityFactor: nil,
            stage: .upscaling,
            onProgress: onProgress
        )
        // 尽早释放源图 / 去噪中间缓冲，压低编码阶段峰值内存
        workingRGBA.removeAll(keepingCapacity: false)

        let producedWidth = sourceWidth * outputScale
        let producedHeight = sourceHeight * outputScale

        try checkCancelled()
        onProgress(.encoding, 0.2)

        // 兜底：若未来模型原生倍率与目标倍率非整除关系，仍支持整图零 CoW 重采样
        if producedWidth != targetWidth || producedHeight != targetHeight {
            upscaledRGBA = try LocalUpscalerTileProcessor.resampleRGBA8(
                upscaledRGBA,
                sourceWidth: producedWidth,
                sourceHeight: producedHeight,
                targetWidth: targetWidth,
                targetHeight: targetHeight
            )
        }

        // 若原图含真透明通道，独立使用 vImage 缩放 Alpha 并合回 RGBA，随后立即释放单通道缓冲
        let hasAlpha: Bool
        if let plane = alphaPlane {
            let scaledAlpha = try LocalUpscalerTileProcessor.resamplePlanar8(
                plane,
                sourceWidth: sourceWidth,
                sourceHeight: sourceHeight,
                targetWidth: targetWidth,
                targetHeight: targetHeight
            )
            alphaPlane = nil
            let pixelCount = targetWidth * targetHeight
            for i in 0..<pixelCount {
                upscaledRGBA[i * 4 + 3] = scaledAlpha[i]
            }
            hasAlpha = true
        } else {
            hasAlpha = false
        }

        try checkCancelled()
        onProgress(.encoding, 0.7)

        let output = try LocalUpscalerTileProcessor.encodeImage(
            rgba: &upscaledRGBA,
            width: targetWidth,
            height: targetHeight,
            hasAlpha: hasAlpha,
            preferredFormat: outputFormat,
            originalSourceData: imageData
        )
        onProgress(.encoding, 1.0)
        return output
    }

    // MARK: - Tiled Core ML Pass

    private func runTiledPass(
        rgba: [UInt8],
        width: Int,
        height: Int,
        spec: LocalUpscalerModelSpec,
        outputScale: Int,
        qualityFactor: Float?,
        stage: LocalUpscaleStage,
        onProgress: @escaping @Sendable (LocalUpscaleStage, Double) -> Void
    ) async throws(LocalUpscaleError) -> [UInt8] {
        let model = try await loadMLModel(for: spec)
        let tileSize = spec.tileSize
        let pad = spec.contextPad
        let step = tileSize - 2 * pad
        let nativeScale = spec.nativeScale
        let needsPerTileDownsample = outputScale < nativeScale
        let outWidth = width * outputScale
        let outHeight = height * outputScale

        let origins = LocalUpscalerTileProcessor.tileOrigins(imageWidth: width, imageHeight: height, step: step)
        guard !origins.isEmpty else {
            throw .invalidSourceImage
        }

        let inputBuffer = try LocalUpscalerTileProcessor.makeReusableBGRAPixelBuffer(size: tileSize)
        var outputRGBA = [UInt8](repeating: 255, count: outWidth * outHeight * 4)
        var scratchDownsampledBGRA: [UInt8] = []

        let qfArray: MLMultiArray?
        if let qualityFactor {
            do {
                let array = try MLMultiArray(shape: [1, 1], dataType: .float32)
                array[0] = NSNumber(value: qualityFactor)
                qfArray = array
            } catch {
                throw .inferenceFailed
            }
        } else {
            qfArray = nil
        }

        for (index, origin) in origins.enumerated() {
            try checkCancelled()

            LocalUpscalerTileProcessor.fillBGRAPixelBuffer(
                inputBuffer,
                from: rgba,
                imageWidth: width,
                imageHeight: height,
                tileOriginX: origin.x,
                tileOriginY: origin.y,
                tileSize: tileSize,
                pad: pad
            )

            let outPixelBuffer: CVPixelBuffer
            do {
                outPixelBuffer = try autoreleasepool {
                    var features: [String: MLFeatureValue] = [
                        "image": MLFeatureValue(pixelBuffer: inputBuffer)
                    ]
                    if let qfArray {
                        features["quality_factor"] = MLFeatureValue(multiArray: qfArray)
                    }
                    let provider = try MLDictionaryFeatureProvider(dictionary: features)
                    let prediction = try model.prediction(from: provider)
                    guard let pixelBuffer = prediction.featureValue(for: "output")?.imageBufferValue else {
                        throw LocalUpscaleError.inferenceFailed
                    }
                    return pixelBuffer
                }
            } catch let upscaleError as LocalUpscaleError {
                throw upscaleError
            } catch {
                Log.storage.error("Core ML 推理分块失败: \(String(describing: error))")
                throw .inferenceFailed
            }

            if needsPerTileDownsample {
                try LocalUpscalerTileProcessor.copyCroppedCoreDownsampled(
                    fromBGRAPixelBuffer: outPixelBuffer,
                    scratchDownsampledBGRA: &scratchDownsampledBGRA,
                    into: &outputRGBA,
                    outputWidth: outWidth,
                    outputHeight: outHeight,
                    tileOriginX: origin.x,
                    tileOriginY: origin.y,
                    sourceWidth: width,
                    sourceHeight: height,
                    tileSize: tileSize,
                    step: step,
                    pad: pad,
                    nativeScale: nativeScale,
                    targetScale: outputScale
                )
            } else {
                LocalUpscalerTileProcessor.copyCroppedCore(
                    fromBGRAPixelBuffer: outPixelBuffer,
                    into: &outputRGBA,
                    outputWidth: outWidth,
                    outputHeight: outHeight,
                    tileOriginX: origin.x,
                    tileOriginY: origin.y,
                    sourceWidth: width,
                    sourceHeight: height,
                    step: step,
                    pad: pad,
                    scale: nativeScale
                )
            }

            let fraction = Double(index + 1) / Double(origins.count)
            onProgress(stage, fraction)
        }

        // 离开作用域后释放 MLModel 引用，避免数十 MB 权重常驻内存
        return outputRGBA
    }

    private func loadMLModel(for spec: LocalUpscalerModelSpec) async throws(LocalUpscaleError) -> MLModel {
        guard let packageURL = await modelStore.installedPackageURL(for: spec.id) else {
            throw .modelNotInstalled(spec.id)
        }

        let compiledURL = compiledModelURL(for: spec.id)
        let config = MLModelConfiguration()
        config.computeUnits = spec.computeUnits == .all ? .all : .cpuAndGPU

        if FileManager.default.fileExists(atPath: compiledURL.path) {
            if let cached = try? MLModel(contentsOf: compiledURL, configuration: config) {
                return cached
            }
            try? FileManager.default.removeItem(at: compiledURL)
        }

        do {
            try ensureCompiledDirectoryExcludedFromBackup()
            let temporaryCompiledURL = try await MLModel.compileModel(at: packageURL)
            let fm = FileManager.default
            let stillInstalled = await modelStore.installedPackageURL(for: spec.id) != nil
            if Task.isCancelled || !stillInstalled {
                try? fm.removeItem(at: temporaryCompiledURL)
                throw Task.isCancelled ? LocalUpscaleError.cancelled : LocalUpscaleError.modelNotInstalled(spec.id)
            }
            if fm.fileExists(atPath: compiledURL.path) {
                try fm.removeItem(at: compiledURL)
            }
            try fm.moveItem(at: temporaryCompiledURL, to: compiledURL)
            return try MLModel(contentsOf: compiledURL, configuration: config)
        } catch let upscaleError as LocalUpscaleError {
            throw upscaleError
        } catch {
            Log.storage.error(
                "编译或加载 Core ML 模型失败 (\(spec.id.rawValue, privacy: .public)): \(String(describing: error))"
            )
            throw .modelCompilationFailed
        }
    }

    private func compiledModelURL(for id: LocalUpscalerModelID) -> URL {
        compiledDirectoryURL.appending(path: "\(id.rawValue).mlmodelc", directoryHint: .isDirectory)
    }

    private func ensureCompiledDirectoryExcludedFromBackup() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: compiledDirectoryURL, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = compiledDirectoryURL
        try mutableURL.setResourceValues(values)
    }

    private func checkCancelled() throws(LocalUpscaleError) {
        if Task.isCancelled {
            throw .cancelled
        }
    }
}
