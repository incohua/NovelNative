import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Focused Inpainting 的裁切与羽化回贴几何方案。
nonisolated struct FocusedInpaintPlan: Equatable, Sendable {
    /// 聚焦裁切目标像素上限（1MP，保证高精度细节且 Opus 免费重绘）。
    static let maxTargetPixels = 1_048_576

    var sourceWidth: Int
    var sourceHeight: Int
    /// 用户在原图坐标系（`0...1`）下框选的目标区域。
    var selectionNormalizedRect: CGRect
    /// 包含 Minimum Context Area 留白后的归一化裁切框（`0...1`）。
    var cropNormalizedRect: CGRect
    /// 源图整数像素坐标系下的裁切矩形（左上角原点，严密钳制在源图边界内）。
    var cropPixelRect: CGRect
    /// 发送给服务端 `infill` 的 64 像素对齐高清目标尺寸（总像素 `<= 1_048_576`）。
    var targetWidth: Int
    var targetHeight: Int
    /// 裁切框局部归一化坐标系（`0...1`）中实际用户框选区域。
    var selectionInCropRect: CGRect
    /// 回贴合成时的羽化半径（原图像素）。
    var featherRadiusPixels: CGFloat
    /// 本次聚焦重绘使用的最小上下文比例（用于重开重绘画布时回显恢复）。
    var minContextRatio: Double = 0.25

    var targetPixels: Int {
        targetWidth * targetHeight
    }
}

/// 生成会话期间持有的 Focused Inpainting 上下文，用于服务端返回后无缝羽化回贴回完整原图。
nonisolated struct FocusedInpaintContext: Equatable, Sendable {
    var originalSourceData: Data
    var plan: FocusedInpaintPlan
    var maskPNGData: Data
}

/// Focused Inpainting（局部聚焦高清重绘）后台裁切、1MP 放大与羽化回贴处理器。
nonisolated enum FocusedInpaintProcessor {
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 按用户框选区域与最小上下文比例计算精确裁切框与 `<= 1MP` 的 64 网格目标重绘尺寸。
    static func makePlan(
        sourceWidth: Int,
        sourceHeight: Int,
        normalizedSelection: CGRect,
        minContextRatio: Double
    ) -> FocusedInpaintPlan {
        let safeW = max(64, sourceWidth)
        let safeH = max(64, sourceHeight)

        let clampedSel = clampedNormalizedRect(normalizedSelection)
        // 至少保留 5% 上下文留白，既为重绘提供周边语义上下文，也保证羽化蒙版在选区边界有足够过渡空间
        let safeContext = min(max(minContextRatio, 0.05), 0.60)

        let selPixW = max(16.0, clampedSel.width * Double(safeW))
        let selPixH = max(16.0, clampedSel.height * Double(safeH))
        let selCenterX = clampedSel.midX * Double(safeW)
        let selCenterY = clampedSel.midY * Double(safeH)

        // Minimum Context Area：在选区四周扩展上下文字段，同时严守原图边界
        let padW = selPixW * safeContext
        let padH = selPixH * safeContext
        let desiredCropW = min(Double(safeW), selPixW + padW * 2.0)
        let desiredCropH = min(Double(safeH), selPixH + padH * 2.0)

        let rawMinX = selCenterX - desiredCropW * 0.5
        let rawMinY = selCenterY - desiredCropH * 0.5
        let clampedMinX = min(max(0.0, rawMinX), Double(safeW) - desiredCropW)
        let clampedMinY = min(max(0.0, rawMinY), Double(safeH) - desiredCropH)

        let cropX = Int(floor(clampedMinX))
        let cropY = Int(floor(clampedMinY))
        let cropW = min(safeW - cropX, max(16, Int(ceil(desiredCropW))))
        let cropH = min(safeH - cropY, max(16, Int(ceil(desiredCropH))))
        let cropPixelRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)

        let cropNormalizedRect = CGRect(
            x: Double(cropX) / Double(safeW),
            y: Double(cropY) / Double(safeH),
            width: Double(cropW) / Double(safeW),
            height: Double(cropH) / Double(safeH)
        )

        let selectionInCropRect = CGRect(
            x: min(max((clampedSel.minX - cropNormalizedRect.minX) / max(cropNormalizedRect.width, 1e-6), 0.0), 1.0),
            y: min(max((clampedSel.minY - cropNormalizedRect.minY) / max(cropNormalizedRect.height, 1e-6), 0.0), 1.0),
            width: min(max(clampedSel.width / max(cropNormalizedRect.width, 1e-6), 0.01), 1.0),
            height: min(max(clampedSel.height / max(cropNormalizedRect.height, 1e-6), 0.01), 1.0)
        )

        // 将裁切框等比放大至接近 1MP（<= 1,048,576 像素），并严格对齐 64 像素网格以享受 Opus 免费额度
        let aspect = Double(cropW) / Double(cropH)
        let idealH = sqrt(Double(FocusedInpaintPlan.maxTargetPixels) / aspect)
        let idealW = idealH * aspect
        var targetW = max(64, Int(floor(idealW / 64.0)) * 64)
        var targetH = max(64, Int(floor(idealH / 64.0)) * 64)
        while targetW * targetH > FocusedInpaintPlan.maxTargetPixels {
            if targetW >= targetH && targetW > 64 {
                targetW -= 64
            } else if targetH > 64 {
                targetH -= 64
            } else {
                break
            }
        }

        let feather = max(2.0, min(16.0, CGFloat(min(cropW, cropH)) * 0.02))
        return FocusedInpaintPlan(
            sourceWidth: safeW,
            sourceHeight: safeH,
            selectionNormalizedRect: clampedSel,
            cropNormalizedRect: cropNormalizedRect,
            cropPixelRect: cropPixelRect,
            targetWidth: targetW,
            targetHeight: targetH,
            selectionInCropRect: selectionInCropRect,
            featherRadiusPixels: feather,
            minContextRatio: safeContext
        )
    }

    /// 在后台裁切源图并等比放大至 1MP 目标尺寸，同时渲染聚焦坐标系下的黑白蒙版 PNG。
    @concurrent
    static func prepareCropAndMask(
        sourceImageData: Data,
        maskState: InpaintMaskState,
        plan: FocusedInpaintPlan
    ) async -> (croppedSourcePNG: Data, maskPNG: Data)? {
        guard let cgSource = decodeOrientedCGImage(from: sourceImageData) else {
            return nil
        }

        let boundedCrop = plan.cropPixelRect.intersection(
            CGRect(x: 0, y: 0, width: cgSource.width, height: cgSource.height)
        )
        guard boundedCrop.width >= 1, boundedCrop.height >= 1,
            let cropped = cgSource.cropping(to: boundedCrop)
        else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil,
                width: plan.targetWidth,
                height: plan.targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: plan.targetWidth, height: plan.targetHeight))
        guard let scaledImage = context.makeImage(),
            let croppedSourcePNG = encodePNG(scaledImage)
        else {
            return nil
        }

        let maskPNG: Data?
        if maskState.hasPaintedRegion,
            let paintedMask = maskState.renderMaskPNG(
                width: plan.targetWidth,
                height: plan.targetHeight,
                cropNormalizedRect: plan.cropNormalizedRect,
                selectionNormalizedRect: plan.selectionNormalizedRect
            ),
            hasAnyWhitePixel(inMaskPNG: paintedMask)
        {
            maskPNG = paintedMask
        } else {
            // 框内未涂抹笔触（或笔触全落在聚焦框外部）时，回退为整个聚焦选区框执行重绘、四周上下文留白区域填黑保留
            maskPNG = renderSolidSelectionMask(
                width: plan.targetWidth,
                height: plan.targetHeight,
                selectionInCropRect: plan.selectionInCropRect
            )
        }

        guard let maskPNG else { return nil }
        return (croppedSourcePNG, maskPNG)
    }

    /// 在后台将服务端返回的聚焦重绘结果按软边羽化蒙版无缝合成回完整原图，保持原图精确像素尺寸。
    @concurrent
    static func compositeResult(
        inpaintedCropData: Data,
        ontoOriginal sourceImageData: Data,
        plan: FocusedInpaintPlan,
        maskPNGData: Data
    ) async -> Data? {
        guard let originalImage = decodeOrientedCGImage(from: sourceImageData),
            let cropResultImage = decodeOrientedCGImage(from: inpaintedCropData),
            let rawMaskImage = decodeOrientedCGImage(from: maskPNGData)
        else {
            return nil
        }

        let origW = originalImage.width
        let origH = originalImage.height
        let cropW = max(1, Int(plan.cropPixelRect.width.rounded()))
        let cropH = max(1, Int(plan.cropPixelRect.height.rounded()))

        // 1. 将重绘结果缩回裁切框像素尺寸
        guard let resizedCrop = resizeCGImage(cropResultImage, width: cropW, height: cropH) else {
            return nil
        }

        // 2. 生成与裁切框同尺寸的柔和羽化灰度蒙版（内缩边缘保护，防 cropRect 边缘产生接缝）
        guard
            let featheredMask = buildFeatheredMask(
                from: rawMaskImage,
                width: cropW,
                height: cropH,
                radius: plan.featherRadiusPixels
            )
        else {
            return nil
        }

        // 3. 将羽化蒙版应用到重绘切片并绘制回完整原图画布
        guard let maskedPatch = applyAlphaMask(featheredMask, to: resizedCrop) else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let finalContext = CGContext(
                data: nil,
                width: origW,
                height: origH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return nil
        }
        finalContext.interpolationQuality = .high
        finalContext.draw(originalImage, in: CGRect(x: 0, y: 0, width: origW, height: origH))

        // CoreGraphics 原点在左下角，需要将左上角坐标系的 cropPixelRect 翻转到 CG Y 轴
        let cgDrawRect = CGRect(
            x: plan.cropPixelRect.minX,
            y: CGFloat(origH) - plan.cropPixelRect.maxY,
            width: CGFloat(cropW),
            height: CGFloat(cropH)
        )
        finalContext.draw(maskedPatch, in: cgDrawRect)

        guard let finalImage = finalContext.makeImage() else {
            return nil
        }
        return encodePNG(finalImage)
    }

    // MARK: - 内部图形工具

    private static func clampedNormalizedRect(_ rect: CGRect) -> CGRect {
        let minX = min(max(rect.minX, 0.0), 0.95)
        let minY = min(max(rect.minY, 0.0), 0.95)
        let maxX = min(max(rect.maxX, minX + 0.05), 1.0)
        let maxY = min(max(rect.maxY, minY + 0.05), 1.0)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func renderSolidSelectionMask(
        width: Int,
        height: Int,
        selectionInCropRect: CGRect
    ) -> Data? {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else {
            return nil
        }
        context.setFillColor(gray: 0.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // 翻转 Y 轴以匹配左上角坐标系
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1.0, y: -1.0)
        context.setFillColor(gray: 1.0, alpha: 1.0)
        let whiteRect = CGRect(
            x: selectionInCropRect.minX * CGFloat(width),
            y: selectionInCropRect.minY * CGFloat(height),
            width: selectionInCropRect.width * CGFloat(width),
            height: selectionInCropRect.height * CGFloat(height)
        )
        context.fill(whiteRect)

        guard let cgImage = context.makeImage() else { return nil }
        return encodePNG(cgImage)
    }

    private static func buildFeatheredMask(
        from rawMask: CGImage,
        width: Int,
        height: Int,
        radius: CGFloat
    ) -> CGImage? {
        guard let resizedMask = resizeGrayMask(rawMask, width: width, height: height) else {
            return nil
        }
        guard radius > 0.5 else { return resizedMask }
        let ciMask = CIImage(cgImage: resizedMask)
        let blurred =
            ciMask
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(radius * 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        return sharedCIContext.createCGImage(blurred, from: CGRect(x: 0, y: 0, width: width, height: height))
    }

    private static func applyAlphaMask(_ grayMask: CGImage, to image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard
            let maskContext = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else {
            return nil
        }
        maskContext.draw(grayMask, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let normalizedGray = maskContext.makeImage(),
            let dataProvider = normalizedGray.dataProvider,
            let cgMask = CGImage(
                maskWidth: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: normalizedGray.bytesPerRow,
                provider: dataProvider,
                decode: [1, 0],  // CGImage mask: 0 不透明、1 透明；我们的蒙版白色(1)重绘、黑色(0)保留，故需反相映射
                shouldInterpolate: true
            )
        else {
            return nil
        }
        return image.masking(cgMask)
    }

    private static func decodeOrientedCGImage(from data: Data) -> CGImage? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawW = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let rawH = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxSide = max(rawW, rawH, 64)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func resizeCGImage(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        if image.width == width && image.height == height {
            return image
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func resizeGrayMask(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func hasAnyWhitePixel(inMaskPNG data: Data) -> Bool {
        guard let cgImage = DataImageView.decodeCGImage(from: data, maxPixelSize: 64) else {
            return false
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return false }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard
            let context = CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else {
            return false
        }
        context.setBlendMode(.copy)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bytes.contains { $0 > 0 }
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        guard let mutableData = CFDataCreateMutable(nil, 0),
            let destination = CGImageDestinationCreateWithData(
                mutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }
}
