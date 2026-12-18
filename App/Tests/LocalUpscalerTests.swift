import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import NovelCore
import Testing
import UniformTypeIdentifiers
import zlib

@testable import NovelNative

@Suite("LocalUpscaler")
@MainActor
struct LocalUpscalerTests {
    @Test("Reflect 镜像索引在负越界、正越界与单像素边长下均安全折叠")
    func mirrorIndexBounds() {
        #expect(LocalUpscalerTileProcessor.mirrorIndex(-3, length: 4) == 3)
        #expect(LocalUpscalerTileProcessor.mirrorIndex(-1, length: 4) == 1)
        #expect(LocalUpscalerTileProcessor.mirrorIndex(0, length: 4) == 0)
        #expect(LocalUpscalerTileProcessor.mirrorIndex(4, length: 4) == 2)
        #expect(LocalUpscalerTileProcessor.mirrorIndex(5, length: 4) == 1)
        #expect(LocalUpscalerTileProcessor.mirrorIndex(-5, length: 1) == 0)
        #expect(LocalUpscalerTileProcessor.mirrorIndex(7, length: 1) == 0)
    }

    @Test("Reflect 填块与 Crop Core 中心裁切往返逐像素精确还原且无通道错位")
    func tiledCropCoreRoundTripIsBitExact() throws {
        let width = 300
        let height = 270
        let tileSize = 256
        let pad = 16
        let step = tileSize - 2 * pad

        var srcRGBA = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                srcRGBA[idx] = UInt8((x * 7 + y) % 256)  // R
                srcRGBA[idx + 1] = UInt8((y * 11 + x) % 256)  // G
                srcRGBA[idx + 2] = UInt8(((x ^ y) * 3) % 256)  // B
                srcRGBA[idx + 3] = 255
            }
        }

        let reusableBuffer = try LocalUpscalerTileProcessor.makeReusableBGRAPixelBuffer(size: tileSize)
        var dstRGBA = [UInt8](repeating: 0, count: width * height * 4)
        let origins = LocalUpscalerTileProcessor.tileOrigins(imageWidth: width, imageHeight: height, step: step)
        #expect(origins.count == 4)

        for origin in origins {
            LocalUpscalerTileProcessor.fillBGRAPixelBuffer(
                reusableBuffer,
                from: srcRGBA,
                imageWidth: width,
                imageHeight: height,
                tileOriginX: origin.x,
                tileOriginY: origin.y,
                tileSize: tileSize,
                pad: pad
            )
            // 恒等传递验证：输入 32BGRA 缓冲直接作为 1x 输出裁切回写
            LocalUpscalerTileProcessor.copyCroppedCore(
                fromBGRAPixelBuffer: reusableBuffer,
                into: &dstRGBA,
                outputWidth: width,
                outputHeight: height,
                tileOriginX: origin.x,
                tileOriginY: origin.y,
                sourceWidth: width,
                sourceHeight: height,
                step: step,
                pad: pad,
                scale: 1
            )
        }

        #expect(dstRGBA == srcRGBA)
    }

    @Test("透明 PNG 检出独立 Alpha 通道并可独立缩放，不透明 PNG 零开销跳过 Alpha")
    func alphaDetectionAndResampling() throws {
        let transparentPNG = makeTestPNG(width: 16, height: 12, alpha: 120)
        let decodedTransparent = try LocalUpscalerTileProcessor.decodeNormalizedRGBA(from: transparentPNG)
        #expect(decodedTransparent.alphaPlane != nil)
        if let plane = decodedTransparent.alphaPlane {
            let scaledAlpha = try LocalUpscalerTileProcessor.resamplePlanar8(
                plane,
                sourceWidth: 16,
                sourceHeight: 12,
                targetWidth: 32,
                targetHeight: 24
            )
            #expect(scaledAlpha.count == 32 * 24)
            #expect(scaledAlpha[0] < 200)
        }

        let opaquePNG = makeTestPNG(width: 16, height: 12, alpha: 255)
        let decodedOpaque = try LocalUpscalerTileProcessor.decodeNormalizedRGBA(from: opaquePNG)
        #expect(decodedOpaque.alphaPlane == nil)

        // NovelAI V5 stealth_pngcomp 隐写会把不透明图 Alpha 置为 254，必须按不透明快路径跳过，避免多占数百 MB 峰值
        let stealthV5PNG = makeTestPNG(width: 16, height: 12, alpha: 254)
        let decodedStealth = try LocalUpscalerTileProcessor.decodeNormalizedRGBA(from: stealthV5PNG)
        #expect(decodedStealth.alphaPlane == nil)
    }

    @Test("全部 8 种 EXIF 方向（含 5/7 镜像旋转）转正后宽高与四角色块像素精确一致")
    func allEightEXIFOrientationsDecodeCorrectly() throws {
        let uprightW = 6
        let uprightH = 4
        // 四角色块：左上红、右上绿、左下蓝、右下黄
        let expectedTL: (UInt8, UInt8, UInt8) = (255, 0, 0)
        let expectedTR: (UInt8, UInt8, UInt8) = (0, 255, 0)
        let expectedBL: (UInt8, UInt8, UInt8) = (0, 0, 255)
        let expectedBR: (UInt8, UInt8, UInt8) = (255, 255, 0)

        for orientation: UInt32 in 1...8 {
            let tiffData = makeOrientedQuadrantTIFF(
                uprightWidth: uprightW,
                uprightHeight: uprightH,
                orientation: orientation
            )
            let decoded = try LocalUpscalerTileProcessor.decodeNormalizedRGBA(from: tiffData)
            #expect(decoded.width == uprightW)
            #expect(decoded.height == uprightH)

            func rgbAt(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
                let idx = (y * decoded.width + x) * 4
                return (decoded.rgba[idx], decoded.rgba[idx + 1], decoded.rgba[idx + 2])
            }

            let tl = rgbAt(0, 0)
            let tr = rgbAt(uprightW - 1, 0)
            let bl = rgbAt(0, uprightH - 1)
            let br = rgbAt(uprightW - 1, uprightH - 1)
            #expect(tl == expectedTL, "EXIF \(orientation) 左上角像素不匹配: \(tl)")
            #expect(tr == expectedTR, "EXIF \(orientation) 右上角像素不匹配: \(tr)")
            #expect(bl == expectedBL, "EXIF \(orientation) 左下角像素不匹配: \(bl)")
            #expect(br == expectedBR, "EXIF \(orientation) 右下角像素不匹配: \(br)")
        }
    }

    @Test("4x 到 2x 按 Tile 流式 Lanczos 下采样零全图 4x 缓冲且通道与尺寸精确")
    func perTile4xTo2xDownsampleMatchesExpectedColorAndDimensions() throws {
        let sourceW = 32
        let sourceH = 24
        let tileSize = 64
        let pad = 8
        let step = tileSize - 2 * pad
        let nativeScale = 4
        let targetScale = 2
        let outW = sourceW * targetScale
        let outH = sourceH * targetScale

        let nativeTileDim = tileSize * nativeScale
        let nativeBuffer = try LocalUpscalerTileProcessor.makeReusableBGRAPixelBuffer(size: nativeTileDim)
        CVPixelBufferLockBaseAddress(nativeBuffer, [])
        if let base = CVPixelBufferGetBaseAddress(nativeBuffer)?.assumingMemoryBound(to: UInt8.self) {
            let rowBytes = CVPixelBufferGetBytesPerRow(nativeBuffer)
            for y in 0..<nativeTileDim {
                for x in 0..<nativeTileDim {
                    let idx = y * rowBytes + x * 4
                    // 32BGRA: B=40, G=120, R=210, A=255
                    base[idx] = 40
                    base[idx + 1] = 120
                    base[idx + 2] = 210
                    base[idx + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(nativeBuffer, [])

        var dstRGBA = [UInt8](repeating: 0, count: outW * outH * 4)
        var scratch: [UInt8] = []
        try LocalUpscalerTileProcessor.copyCroppedCoreDownsampled(
            fromBGRAPixelBuffer: nativeBuffer,
            scratchDownsampledBGRA: &scratch,
            into: &dstRGBA,
            outputWidth: outW,
            outputHeight: outH,
            tileOriginX: 0,
            tileOriginY: 0,
            sourceWidth: sourceW,
            sourceHeight: sourceH,
            tileSize: tileSize,
            step: step,
            pad: pad,
            nativeScale: nativeScale,
            targetScale: targetScale
        )

        #expect(scratch.count == (tileSize * targetScale) * (tileSize * targetScale) * 4)
        // 验证 BGRA -> RGBA 通道无反转且无黑边
        for idx in stride(from: 0, to: dstRGBA.count, by: 4) {
            #expect(abs(Int(dstRGBA[idx]) - 210) <= 2)
            #expect(abs(Int(dstRGBA[idx + 1]) - 120) <= 2)
            #expect(abs(Int(dstRGBA[idx + 2]) - 40) <= 2)
            #expect(dstRGBA[idx + 3] == 255)
        }

        let encoded = try LocalUpscalerTileProcessor.encodeImage(
            rgba: &dstRGBA,
            width: outW,
            height: outH,
            hasAlpha: false,
            preferredFormat: .png,
            originalSourceData: Data()
        )
        #expect(encoded.width == outW)
        #expect(encoded.height == outH)
        #expect(encoded.imageData.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    }

    @Test("设备物理内存上限区分 6GB 与 8GB+ 机型")
    func physicalMemoryLimits() {
        #expect(LocalUpscalerTileProcessor.maxOutputPixels(physicalMemoryBytes: 6_000_000_000) == 24_000_000)
        #expect(LocalUpscalerTileProcessor.maxOutputPixels(physicalMemoryBytes: 8_000_000_000) == 36_000_000)
    }

    @Test("会话模型自动记忆偏好、一键下载缺失模型并完成放大且保真 PNG 元数据")
    func sessionModelDownloadsAndUpscalesEndToEnd() async throws {
        let suite = TestModelFactory.makeTestUserDefaults()
        let store = InMemoryLocalUpscalerModelStore(installedIDs: [])
        let engine = PreviewLocalUpscalerEngine()

        let sourcePNG = makeNovelAIPNG(width: 32, height: 24, prompt: "1girl, masterpiece, scenic sunset")
        let target = LocalUpscaleTarget(
            sourceData: sourcePNG,
            width: 32,
            height: 24,
            preferredOutputFormat: .png
        )

        let session = LocalUpscaleSessionModel(
            target: target,
            modelStore: store,
            engine: engine,
            userDefaults: suite,
            backgroundGuard: .noop()
        )
        await session.refreshModelStatuses()

        session.scale = .x4
        session.preset = .photoQuality
        session.denoiseLevel = .light
        #expect(session.outputWidth == 128)
        #expect(session.outputHeight == 96)
        #expect(session.missingModelSpecs.map(\.id) == [.fbcnnDenoise1x, .nomosWebPhotoRealPLKSR4x])

        // 偏好重载验证
        let reloaded = LocalUpscaleSessionModel(
            target: target,
            modelStore: store,
            engine: engine,
            userDefaults: suite,
            backgroundGuard: .noop()
        )
        #expect(reloaded.scale == .x4)
        #expect(reloaded.preset == .photoQuality)
        #expect(reloaded.denoiseLevel == .light)

        var completedOutput: LocalUpscaleOutput?
        session.start { output in
            completedOutput = output
        }

        for _ in 0..<80 {
            if completedOutput != nil { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let output = try #require(completedOutput)
        #expect(output.width == 128)
        #expect(output.height == 96)
        #expect(output.format == .png)

        let parsed = try NovelImageMetadataParser.parse(from: output.imageData)
        #expect(parsed.prompt == "1girl, masterpiece, scenic sunset")
        #expect(await store.status(for: .fbcnnDenoise1x).isInstalled)
        #expect(await store.status(for: .nomosWebPhotoRealPLKSR4x).isInstalled)
    }

    @Test("输出尺寸超出设备上限时阻止提交")
    func sessionBlocksOversizedOutput() {
        let suite = TestModelFactory.makeTestUserDefaults()
        let session = LocalUpscaleSessionModel(
            target: LocalUpscaleTarget(
                sourceData: Data(),
                width: 3_000,
                height: 3_000,
                preferredOutputFormat: .png
            ),
            modelStore: InMemoryLocalUpscalerModelStore(),
            engine: PreviewLocalUpscalerEngine(maxPixels: 24_000_000, maxEdge: 8_192),
            userDefaults: suite,
            backgroundGuard: .noop()
        )
        session.scale = .x4
        #expect(session.exceedsDeviceLimit)
        #expect(!session.canStart)
    }

    @Test("设置页模型管理支持下载、删除与一键清空并同步汇总")
    func settingsModelLifecycle() async throws {
        let store = InMemoryLocalUpscalerModelStore(installedIDs: [])
        let model = LocalUpscaleModelsSettingsModel(modelStore: store)
        await model.refreshStatuses()
        #expect(model.installedCount == 0)
        #expect(model.totalInstalledBytes == 0)

        model.download(.hfa2kSpan2x)
        for _ in 0..<50 {
            if model.status(for: .hfa2kSpan2x).isInstalled { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(model.installedCount == 1)
        #expect(model.totalInstalledBytes > 0)

        await model.removeAll()
        #expect(model.installedCount == 0)
        #expect(model.totalInstalledBytes == 0)
    }

    @Test("图库本地放大入库创建新图、继承原图参数与标签且不覆盖原图")
    func galleryIngestPreservesSourceAndTags() async throws {
        let container = AppDependencies.makeModelContainer(inMemory: true)
        let files = InMemoryImageFileStore()
        let gallery = GalleryModel(
            modelContainer: container,
            imageFiles: files,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            userDefaults: TestModelFactory.makeTestUserDefaults()
        )
        gallery.load()

        let sourcePNG = makeTestPNG(width: 64, height: 64, alpha: 255)
        let params = ImageGenerationParams(
            prompt: "scenic mountain lake",
            negativePrompt: "blurry"
        )
        let ids = gallery.ingestGeneratedImages(
            [GeneratedImage(data: sourcePNG, seed: 42, format: .png)],
            params: params,
            resolvedDimensions: [(64, 64)]
        )
        let originalID = try #require(ids.first)
        let original = try #require(gallery.record(for: originalID))
        gallery.addCustomTag("壁纸", to: original)

        let upscaledPNG = makeTestPNG(width: 128, height: 128, alpha: 255)
        let newID = gallery.ingestLocalUpscaledImage(
            LocalUpscaleOutput(imageData: upscaledPNG, width: 128, height: 128, format: .png),
            sourceRecord: original
        )

        #expect(newID != originalID)
        #expect(gallery.records.count == 2)
        let upscaled = try #require(gallery.record(for: newID))
        #expect(upscaled.width == 128)
        #expect(upscaled.height == 128)
        #expect(upscaled.prompt == "scenic mountain lake")
        #expect(upscaled.negativePrompt == "blurry")
        #expect(upscaled.customTags.contains("壁纸"))
        // 原图完好无损
        let untouched = try #require(gallery.record(for: originalID))
        #expect(untouched.width == 64)
    }

    // MARK: - Helpers

    private func makeOrientedQuadrantTIFF(
        uprightWidth: Int,
        uprightHeight: Int,
        orientation: UInt32
    ) -> Data {
        let isSwapped = (5...8).contains(orientation)
        let rawW = isSwapped ? uprightHeight : uprightWidth
        let rawH = isSwapped ? uprightWidth : uprightHeight
        var rawBytes = [UInt8](repeating: 255, count: rawW * rawH * 4)

        for uy in 0..<uprightHeight {
            for ux in 0..<uprightWidth {
                let isRight = ux >= uprightWidth / 2
                let isBottom = uy >= uprightHeight / 2
                let color: (UInt8, UInt8, UInt8) =
                    switch (isRight, isBottom) {
                    case (false, false): (255, 0, 0)  // 左上红
                    case (true, false): (0, 255, 0)  // 右上绿
                    case (false, true): (0, 0, 255)  // 左下蓝
                    case (true, true): (255, 255, 0)  // 右下黄
                    }

                let rx: Int
                let ry: Int
                switch orientation {
                case 1:
                    rx = ux
                    ry = uy
                case 2:
                    rx = uprightWidth - 1 - ux
                    ry = uy
                case 3:
                    rx = uprightWidth - 1 - ux
                    ry = uprightHeight - 1 - uy
                case 4:
                    rx = ux
                    ry = uprightHeight - 1 - uy
                case 5:
                    rx = uy
                    ry = ux
                case 6:
                    rx = uy
                    ry = uprightWidth - 1 - ux
                case 7:
                    rx = uprightHeight - 1 - uy
                    ry = uprightWidth - 1 - ux
                case 8:
                    rx = uprightHeight - 1 - uy
                    ry = ux
                default:
                    rx = ux
                    ry = uy
                }

                let idx = (ry * rawW + rx) * 4
                rawBytes[idx] = color.0
                rawBytes[idx + 1] = color.1
                rawBytes[idx + 2] = color.2
                rawBytes[idx + 3] = 255
            }
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let provider = CGDataProvider(data: Data(rawBytes) as CFData),
            let cgImage = CGImage(
                width: rawW,
                height: rawH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: rawW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else {
            return Data()
        }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.tiff.identifier as CFString, 1, nil) else {
            return Data()
        }
        let properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        CGImageDestinationFinalize(dest)
        return output as Data
    }

    private func makeTestPNG(width: Int, height: Int, alpha: UInt8) -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            bytes[i * 4] = 80
            bytes[i * 4 + 1] = 160
            bytes[i * 4 + 2] = 220
            bytes[i * 4 + 3] = alpha
        }
        let bitmapInfo: CGBitmapInfo =
            alpha < 255
            ? CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
            : CGBitmapInfo(
                rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
            let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else {
            return Data()
        }
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        CGImageDestinationFinalize(dest)
        return output as Data
    }

    private func makeNovelAIPNG(width: Int, height: Int, prompt: String) -> Data {
        let basePNG = makeTestPNG(width: width, height: height, alpha: 255)
        let commentJSON =
            #"{"prompt":"\#(prompt)","uc":"lowres","steps":28,"scale":5.0,"seed":999,"width":\#(width),"height":\#(height)}"#
        let textChunks = [
            ("Software", "NovelAI"),
            ("Source", "NovelAI Diffusion V4.5 4BDE2A90"),
            ("Comment", commentJSON),
        ]
        var sourceWithChunks = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        sourceWithChunks.append(makePNGChunk(type: "IHDR", payload: Data([0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0])))
        for (key, value) in textChunks {
            var payload = Data(key.utf8)
            payload.append(0)
            payload.append(Data(value.utf8))
            sourceWithChunks.append(makePNGChunk(type: "tEXt", payload: payload))
        }
        sourceWithChunks.append(makePNGChunk(type: "IEND", payload: Data()))
        return PNGMetadataPreserver.copyTextChunks(from: sourceWithChunks, intoPNG: basePNG)
    }

    private func makePNGChunk(type: String, payload: Data) -> Data {
        var chunk = Data()
        var lengthBE = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &lengthBE) { chunk.append(contentsOf: $0) }
        let typeBytes = Data(type.utf8)
        chunk.append(typeBytes)
        chunk.append(payload)
        var crcValue = uLong(crc32(0, nil, 0))
        typeBytes.withUnsafeBytes { buf in
            if let base = buf.bindMemory(to: Bytef.self).baseAddress {
                crcValue = crc32(crcValue, base, uInt(buf.count))
            }
        }
        payload.withUnsafeBytes { buf in
            if let base = buf.bindMemory(to: Bytef.self).baseAddress {
                crcValue = crc32(crcValue, base, uInt(buf.count))
            }
        }
        var crcBE = UInt32(truncatingIfNeeded: crcValue).bigEndian
        withUnsafeBytes(of: &crcBE) { chunk.append(contentsOf: $0) }
        return chunk
    }
}
