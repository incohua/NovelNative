import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import NovelCore
import UniformTypeIdentifiers

/// 本地超分引擎的无状态图像处理内核（脱离 MainActor，可独立单测）：
/// - EXIF 方向转正与 sRGB 8-bit 归一化
/// - vDSP 真透明检测与 vImage 独立 Alpha 通道缩放
/// - Reflect 镜像补边 + Crop Core 中心裁切读写 CVPixelBuffer
/// - 4x→2x Lanczos 超采样与 PNG 元数据保真编码
nonisolated enum LocalUpscalerTileProcessor {
    struct DecodedImage: Sendable {
        let width: Int
        let height: Int
        /// 连续 4 字节/像素的直通（非预乘）sRGB RGBA8 字节数组。
        var rgba: [UInt8]
        /// 仅在检测到真实半透明/全透明像素（`alpha < trueTransparencyAlphaThreshold`）时保留独立单通道 Alpha，否则为 `nil`。
        let alphaPlane: [UInt8]?
    }

    static let maxOutputEdgeLimit = 8_192
    /// 与 `TransparencyCheckerboardView` 保持一致，避免 NovelAI V5 `stealth_pngcomp` 隐写（`alpha = 254`）被误判为真透明图。
    static let trueTransparencyAlphaThreshold: UInt8 = 240

    static func maxOutputPixels(physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        // 4GB / 6GB 机型上限 24MP，8GB 及以上机型上限 36MP，避免单图 8-bit 缓冲引发 Jetsam OOM
        physicalMemoryBytes <= 6_500_000_000 ? 24_000_000 : 36_000_000
    }

    /// Reflect 镜像索引，避免 Tile 边缘出现黑框伪影。
    static func mirrorIndex(_ index: Int, length: Int) -> Int {
        guard length > 1 else { return 0 }
        var value = index
        while value < 0 || value >= length {
            if value < 0 {
                value = -value
            }
            if value >= length {
                value = 2 * (length - 1) - value
            }
        }
        return value
    }

    /// 预计算切块起始坐标（按有效步长 `step = tileSize - 2 * pad` 覆盖整张图像）。
    static func tileOrigins(imageWidth: Int, imageHeight: Int, step: Int) -> [(x: Int, y: Int)] {
        guard imageWidth > 0, imageHeight > 0, step > 0 else { return [] }
        var origins: [(Int, Int)] = []
        var y = 0
        while y < imageHeight {
            var x = 0
            while x < imageWidth {
                origins.append((x, y))
                x += step
            }
            y += step
        }
        return origins
    }

    /// 解码图像字节，自动应用 EXIF 方向转正、归一化到 sRGB 8-bit RGBA，并快速检测真透明通道。
    static func decodeNormalizedRGBA(from data: Data) throws(LocalUpscaleError) -> DecodedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw .invalidSourceImage
        }

        let orientationRaw: UInt32 = {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let value = properties[kCGImagePropertyOrientation] as? UInt32
            else {
                return 1
            }
            return value
        }()

        let orientedWidth: Int
        let orientedHeight: Int
        if (5...8).contains(orientationRaw) {
            orientedWidth = cgImage.height
            orientedHeight = cgImage.width
        } else {
            orientedWidth = cgImage.width
            orientedHeight = cgImage.height
        }

        guard orientedWidth > 0, orientedHeight > 0,
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        else {
            throw .invalidSourceImage
        }

        var rgba = [UInt8](repeating: 0, count: orientedWidth * orientedHeight * 4)
        let bytesPerRow = orientedWidth * 4
        let rendered: Bool = rgba.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                let context = CGContext(
                    data: baseAddress,
                    width: orientedWidth,
                    height: orientedHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                )
            else {
                return false
            }
            context.interpolationQuality = .high
            applyEXIFOrientationTransform(
                orientationRaw,
                orientedWidth: CGFloat(orientedWidth),
                orientedHeight: CGFloat(orientedHeight),
                to: context
            )
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return true
        }
        guard rendered else {
            throw .invalidSourceImage
        }

        let alphaPlane = extractTrueAlphaAndUnpremultiplyIfNeeded(
            rgba: &rgba,
            width: orientedWidth,
            height: orientedHeight,
            sourceAlphaInfo: cgImage.alphaInfo
        )

        return DecodedImage(
            width: orientedWidth,
            height: orientedHeight,
            rgba: rgba,
            alphaPlane: alphaPlane
        )
    }

    /// 创建可跨全部 Tile 原地复用的 32BGRA `CVPixelBuffer`（带 IOSurface 以直连 ANE / Metal GPU）。
    static func makeReusableBGRAPixelBuffer(size: Int) throws(LocalUpscaleError) -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            size,
            size,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw .inferenceFailed
        }
        return buffer
    }

    /// 使用 Reflect 镜像补边将源 RGBA 图像的一块 `tileSize × tileSize` 区域写入可复用 `32BGRA` 缓冲。
    static func fillBGRAPixelBuffer(
        _ pixelBuffer: CVPixelBuffer,
        from rgba: [UInt8],
        imageWidth: Int,
        imageHeight: Int,
        tileOriginX: Int,
        tileOriginY: Int,
        tileSize: Int,
        pad: Int
    ) {
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer)?.assumingMemoryBound(to: UInt8.self) else {
            return
        }
        let dstBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        rgba.withUnsafeBufferPointer { src in
            for ty in 0..<tileSize {
                let sy = mirrorIndex(tileOriginY - pad + ty, length: imageHeight)
                let srcRowOffset = sy * imageWidth * 4
                let dstRowOffset = ty * dstBytesPerRow
                for tx in 0..<tileSize {
                    let sx = mirrorIndex(tileOriginX - pad + tx, length: imageWidth)
                    let sIdx = srcRowOffset + sx * 4
                    let dIdx = dstRowOffset + tx * 4
                    // Core ML ImageType 32BGRA 内存布局为 B, G, R, A
                    base[dIdx] = src[sIdx + 2]
                    base[dIdx + 1] = src[sIdx + 1]
                    base[dIdx + 2] = src[sIdx]
                    base[dIdx + 3] = 255
                }
            }
        }
    }

    /// Crop Core 中心裁切：丢弃输出 Tile 四周 `pad × scale` 上下文边，仅将中心干净区域写入目标 RGBA8 缓冲。
    static func copyCroppedCore(
        fromBGRAPixelBuffer outputBuffer: CVPixelBuffer,
        into dstRGBA: inout [UInt8],
        outputWidth: Int,
        outputHeight: Int,
        tileOriginX: Int,
        tileOriginY: Int,
        sourceWidth: Int,
        sourceHeight: Int,
        step: Int,
        pad: Int,
        scale: Int
    ) {
        CVPixelBufferLockBaseAddress(outputBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(outputBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(outputBuffer)?.assumingMemoryBound(to: UInt8.self) else {
            return
        }
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(outputBuffer)
        let validW = min(step, sourceWidth - tileOriginX) * scale
        let validH = min(step, sourceHeight - tileOriginY) * scale
        let padOffset = pad * scale
        let dstOriginX = tileOriginX * scale
        let dstOriginY = tileOriginY * scale

        dstRGBA.withUnsafeMutableBufferPointer { dst in
            for oy in 0..<validH {
                let dstY = dstOriginY + oy
                guard dstY < outputHeight else { break }
                let srcRowOffset = (padOffset + oy) * srcBytesPerRow
                let dstRowOffset = (dstY * outputWidth + dstOriginX) * 4
                let clampedW = min(validW, outputWidth - dstOriginX)
                for ox in 0..<clampedW {
                    let sIdx = srcRowOffset + (padOffset + ox) * 4
                    let dIdx = dstRowOffset + ox * 4
                    // 32BGRA -> RGBA8
                    dst[dIdx] = base[sIdx + 2]
                    dst[dIdx + 1] = base[sIdx + 1]
                    dst[dIdx + 2] = base[sIdx]
                    dst[dIdx + 3] = 255
                }
            }
        }
    }

    /// 按 Tile 将 4x 原生输出经 `vImage` 高质量 Lanczos 流式下采样至目标倍率并裁切中心干净区域写入输出缓冲，
    /// 彻底避免分配 4x 整图缓冲（节省 ~268 MB 峰值内存），同时利用 Tile 四周 `pad × nativeScale` 上下文像素保证零接缝。
    static func copyCroppedCoreDownsampled(
        fromBGRAPixelBuffer outputBuffer: CVPixelBuffer,
        scratchDownsampledBGRA: inout [UInt8],
        into dstRGBA: inout [UInt8],
        outputWidth: Int,
        outputHeight: Int,
        tileOriginX: Int,
        tileOriginY: Int,
        sourceWidth: Int,
        sourceHeight: Int,
        tileSize: Int,
        step: Int,
        pad: Int,
        nativeScale: Int,
        targetScale: Int
    ) throws(LocalUpscaleError) {
        CVPixelBufferLockBaseAddress(outputBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(outputBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(outputBuffer) else {
            return
        }
        let srcTileDim = tileSize * nativeScale
        let dstTileDim = tileSize * targetScale
        let requiredBytes = dstTileDim * dstTileDim * 4
        if scratchDownsampledBGRA.count != requiredBytes {
            scratchDownsampledBGRA = [UInt8](repeating: 255, count: requiredBytes)
        }

        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(outputBuffer)
        let scaleError: vImage_Error = scratchDownsampledBGRA.withUnsafeMutableBytes { dstRaw in
            var srcBuf = vImage_Buffer(
                data: base,
                height: vImagePixelCount(srcTileDim),
                width: vImagePixelCount(srcTileDim),
                rowBytes: srcBytesPerRow
            )
            var dstBuf = vImage_Buffer(
                data: dstRaw.baseAddress,
                height: vImagePixelCount(dstTileDim),
                width: vImagePixelCount(dstTileDim),
                rowBytes: dstTileDim * 4
            )
            return vImageScale_ARGB8888(
                &srcBuf,
                &dstBuf,
                nil,
                vImage_Flags(kvImageHighQualityResampling)
            )
        }
        guard scaleError == kvImageNoError else {
            throw .outputEncodingFailed
        }

        let validW = min(step, sourceWidth - tileOriginX) * targetScale
        let validH = min(step, sourceHeight - tileOriginY) * targetScale
        let padOffset = pad * targetScale
        let dstOriginX = tileOriginX * targetScale
        let dstOriginY = tileOriginY * targetScale

        scratchDownsampledBGRA.withUnsafeBufferPointer { src in
            dstRGBA.withUnsafeMutableBufferPointer { dst in
                for oy in 0..<validH {
                    let dstY = dstOriginY + oy
                    guard dstY < outputHeight else { break }
                    let srcRowOffset = (padOffset + oy) * dstTileDim * 4
                    let dstRowOffset = (dstY * outputWidth + dstOriginX) * 4
                    let clampedW = min(validW, outputWidth - dstOriginX)
                    for ox in 0..<clampedW {
                        let sIdx = srcRowOffset + (padOffset + ox) * 4
                        let dIdx = dstRowOffset + ox * 4
                        // 32BGRA -> RGBA8
                        dst[dIdx] = src[sIdx + 2]
                        dst[dIdx + 1] = src[sIdx + 1]
                        dst[dIdx + 2] = src[sIdx]
                        dst[dIdx + 3] = 255
                    }
                }
            }
        }
    }

    /// 使用 `vImage` 高质量 Lanczos 对 4x 超分结果精准下采样至 2x（超采样抗锯齿，零 CoW 拷贝）。
    static func resampleRGBA8(
        _ source: [UInt8],
        sourceWidth: Int,
        sourceHeight: Int,
        targetWidth: Int,
        targetHeight: Int
    ) throws(LocalUpscaleError) -> [UInt8] {
        var destination = [UInt8](repeating: 255, count: targetWidth * targetHeight * 4)
        let error: vImage_Error = source.withUnsafeBytes { srcRaw in
            destination.withUnsafeMutableBytes { dstRaw in
                var srcBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcRaw.baseAddress),
                    height: vImagePixelCount(sourceHeight),
                    width: vImagePixelCount(sourceWidth),
                    rowBytes: sourceWidth * 4
                )
                var dstBuf = vImage_Buffer(
                    data: dstRaw.baseAddress,
                    height: vImagePixelCount(targetHeight),
                    width: vImagePixelCount(targetWidth),
                    rowBytes: targetWidth * 4
                )
                return vImageScale_ARGB8888(
                    &srcBuf,
                    &dstBuf,
                    nil,
                    vImage_Flags(kvImageHighQualityResampling)
                )
            }
        }
        guard error == kvImageNoError else {
            throw .outputEncodingFailed
        }
        return destination
    }

    /// 使用 `vImageScale_Planar8` 独立缩放透明通道，避免神经网络把透明底压黑（零 CoW 拷贝）。
    static func resamplePlanar8(
        _ source: [UInt8],
        sourceWidth: Int,
        sourceHeight: Int,
        targetWidth: Int,
        targetHeight: Int
    ) throws(LocalUpscaleError) -> [UInt8] {
        var destination = [UInt8](repeating: 255, count: targetWidth * targetHeight)
        let error: vImage_Error = source.withUnsafeBytes { srcRaw in
            destination.withUnsafeMutableBytes { dstRaw in
                var srcBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: srcRaw.baseAddress),
                    height: vImagePixelCount(sourceHeight),
                    width: vImagePixelCount(sourceWidth),
                    rowBytes: sourceWidth
                )
                var dstBuf = vImage_Buffer(
                    data: dstRaw.baseAddress,
                    height: vImagePixelCount(targetHeight),
                    width: vImagePixelCount(targetWidth),
                    rowBytes: targetWidth
                )
                return vImageScale_Planar8(
                    &srcBuf,
                    &dstBuf,
                    nil,
                    vImage_Flags(kvImageHighQualityResampling)
                )
            }
        }
        guard error == kvImageNoError else {
            throw .outputEncodingFailed
        }
        return destination
    }

    /// 将最终 RGBA8 像素编码为 PNG（或 WebP）并按需把源图 NovelAI PNG 文本元数据块无损搬运至输出 PNG（原地预乘 + 零拷贝 `CGDataProvider`）。
    static func encodeImage(
        rgba: inout [UInt8],
        width: Int,
        height: Int,
        hasAlpha: Bool,
        preferredFormat: ImageOutputFormat,
        originalSourceData: Data
    ) throws(LocalUpscaleError) -> LocalUpscaleOutput {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw .outputEncodingFailed
        }

        let bitmapInfo: CGBitmapInfo
        if hasAlpha {
            // CoreGraphics 编码透明 PNG 推荐使用预乘 Alpha，避免透明像素边缘杂色（原地执行零 CoW 拷贝）
            premultiplyRGBA8(&rgba, width: width, height: height)
            bitmapInfo = CGBitmapInfo(
                rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        } else {
            bitmapInfo = CGBitmapInfo(
                rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        }

        let encodedResult: (data: Data, format: ImageOutputFormat)? = rgba.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return nil }
            return autoreleasepool {
                guard
                    let provider = CGDataProvider(
                        dataInfo: nil,
                        data: baseAddress,
                        size: rawBuffer.count,
                        releaseData: { _, _, _ in }
                    ),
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
                    return nil
                }

                // 优先尝试用户偏好的格式；若当前系统无法编码 WebP 则平滑回退 PNG
                if preferredFormat == .webp,
                    let webpData = encodeCGImage(
                        cgImage,
                        typeIdentifier: UTType.webP.identifier as CFString,
                        quality: 0.94
                    )
                {
                    return (webpData, .webp)
                }

                guard
                    let pngData = encodeCGImage(
                        cgImage,
                        typeIdentifier: UTType.png.identifier as CFString,
                        quality: nil
                    )
                else {
                    return nil
                }
                return (pngData, .png)
            }
        }

        guard let encodedResult else {
            throw .outputEncodingFailed
        }

        if encodedResult.format == .webp {
            return LocalUpscaleOutput(imageData: encodedResult.data, width: width, height: height, format: .webp)
        }
        let metadataPreservedPNG = PNGMetadataPreserver.copyTextChunks(
            from: originalSourceData,
            intoPNG: encodedResult.data
        )
        return LocalUpscaleOutput(
            imageData: metadataPreservedPNG,
            width: width,
            height: height,
            format: .png
        )
    }

    // MARK: - Private Helpers

    private static func encodeCGImage(
        _ image: CGImage,
        typeIdentifier: CFString,
        quality: Double?
    ) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, typeIdentifier, 1, nil) else {
            return nil
        }
        if let quality {
            let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
        } else {
            CGImageDestinationAddImage(destination, image, nil)
        }
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    private static func extractTrueAlphaAndUnpremultiplyIfNeeded(
        rgba: inout [UInt8],
        width: Int,
        height: Int,
        sourceAlphaInfo: CGImageAlphaInfo
    ) -> [UInt8]? {
        switch sourceAlphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return nil
        default:
            break
        }

        let pixelCount = width * height
        guard pixelCount > 0 else { return nil }

        // 先零分配扫描是否含真实透明像素（跳过 NovelAI V5 隐写 `alpha = 254`），仅真透明才分配单通道缓冲
        let hasTrueTransparency: Bool = rgba.withUnsafeBufferPointer { src in
            for i in 0..<pixelCount where src[i * 4 + 3] < trueTransparencyAlphaThreshold {
                return true
            }
            return false
        }
        guard hasTrueTransparency else {
            return nil
        }

        var alphaPlane = [UInt8](repeating: 255, count: pixelCount)
        rgba.withUnsafeBufferPointer { src in
            for i in 0..<pixelCount {
                alphaPlane[i] = src[i * 4 + 3]
            }
        }

        // 反预乘恢复直通 RGB，避免半透明边缘在神经网络推理时发暗
        rgba.withUnsafeMutableBytes { raw in
            var buf = vImage_Buffer(
                data: raw.baseAddress,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: width * 4
            )
            _ = vImageUnpremultiplyData_RGBA8888(&buf, &buf, vImage_Flags(kvImageNoFlags))
        }
        return alphaPlane
    }

    private static func premultiplyRGBA8(_ rgba: inout [UInt8], width: Int, height: Int) {
        rgba.withUnsafeMutableBytes { raw in
            var buf = vImage_Buffer(
                data: raw.baseAddress,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: width * 4
            )
            _ = vImagePremultiplyData_RGBA8888(&buf, &buf, vImage_Flags(kvImageNoFlags))
        }
    }

    private static func applyEXIFOrientationTransform(
        _ orientation: UInt32,
        orientedWidth: CGFloat,
        orientedHeight: CGFloat,
        to context: CGContext
    ) {
        switch orientation {
        case 2:
            context.translateBy(x: orientedWidth, y: 0)
            context.scaleBy(x: -1, y: 1)
        case 3:
            context.translateBy(x: orientedWidth, y: orientedHeight)
            context.rotate(by: .pi)
        case 4:
            context.translateBy(x: 0, y: orientedHeight)
            context.scaleBy(x: 1, y: -1)
        case 5:
            // EXIF 5（LeftMirrored）：(x, y) -> (W - y, H - x)
            context.translateBy(x: orientedWidth, y: orientedHeight)
            context.rotate(by: .pi / 2)
            context.scaleBy(x: -1, y: 1)
        case 6:
            context.translateBy(x: 0, y: orientedHeight)
            context.rotate(by: -.pi / 2)
        case 7:
            // EXIF 7（RightMirrored）：(x, y) -> (y, x)
            context.rotate(by: .pi / 2)
            context.scaleBy(x: 1, y: -1)
        case 8:
            context.translateBy(x: orientedWidth, y: 0)
            context.rotate(by: .pi / 2)
        default:
            break
        }
    }
}
