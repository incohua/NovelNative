import CoreGraphics
import Foundation
import ImageIO
import NovelCore
import UniformTypeIdentifiers

/// 将相册选取的原始图像（含 HEIC / 48MP 相机照片）在后台转码并规整尺寸为服务端通用的 PNG / JPEG。
nonisolated enum ReferenceImageNormalizer {
    @concurrent
    static func normalizePickedImageData(_ rawData: Data, maxPixelDimension: Int = 1_536) async -> Data? {
        guard !rawData.isEmpty,
            let source = CGImageSourceCreateWithData(rawData as CFData, nil)
        else {
            return nil
        }

        let safeMax = max(256, maxPixelDimension)
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: safeMax,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        let hasAlpha = imageHasAlpha(cgImage.alphaInfo)
        let targetType = hasAlpha ? UTType.png.identifier : UTType.jpeg.identifier
        guard let mutableData = CFDataCreateMutable(nil, 0),
            let destination = CGImageDestinationCreateWithData(mutableData, targetType as CFString, 1, nil)
        else {
            return nil
        }

        if hasAlpha {
            CGImageDestinationAddImage(destination, cgImage, nil)
        } else {
            let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        }

        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    /// 按 NovelAI V4.5 官方精确参考画布契约规整参考图：选最接近的 `1024×1536` / `1536×1024` / `1472×1472`，等比缩放居中并以纯黑补边导出 PNG。
    @concurrent
    static func normalizeDirectorReferenceV45(_ rawData: Data) async -> Data? {
        guard !rawData.isEmpty,
            let source = CGImageSourceCreateWithData(rawData as CFData, nil)
        else {
            return nil
        }

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_536,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary),
            cgImage.width > 0,
            cgImage.height > 0
        else {
            return nil
        }

        let (targetWidth, targetHeight) = PreciseReferenceBucket.v45CanvasSize(
            width: cgImage.width,
            height: cgImage.height
        )

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard
            let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: bitmapInfo.rawValue
            )
        else {
            return nil
        }

        context.interpolationQuality = .high
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

        let scale = min(
            Double(targetWidth) / Double(cgImage.width),
            Double(targetHeight) / Double(cgImage.height)
        )
        let drawWidth = (Double(cgImage.width) * scale).rounded()
        let drawHeight = (Double(cgImage.height) * scale).rounded()
        let originX = ((Double(targetWidth) - drawWidth) * 0.5).rounded()
        let originY = ((Double(targetHeight) - drawHeight) * 0.5).rounded()
        context.draw(
            cgImage,
            in: CGRect(x: originX, y: originY, width: drawWidth, height: drawHeight)
        )

        guard let outputImage = context.makeImage() else {
            return nil
        }
        return encodePNG(outputImage)
    }

    /// 按 NovelAI V5 官方精准参考 97 档比例桶规范预处理参考图：等比覆盖（cover）并居中裁切，保留 Alpha 透明通道；
    /// 已精确匹配目标桶尺寸且无 EXIF 旋转的 PNG 原样透传。
    @concurrent
    static func normalizeDirectorReferenceV5(_ rawData: Data) async -> Data? {
        guard !rawData.isEmpty,
            let source = CGImageSourceCreateWithData(rawData as CFData, nil)
        else {
            return nil
        }

        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let rawWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let rawHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            rawWidth > 0,
            rawHeight > 0
        {
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let isPNG = CGImageSourceGetType(source) == (UTType.png.identifier as CFString)
            let target = PreciseReferenceBucket.v5TargetSize(width: rawWidth, height: rawHeight)
            if isPNG && orientation == 1 && rawWidth == target.width && rawHeight == target.height {
                return rawData
            }
        }

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 4_096,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary),
            cgImage.width > 0,
            cgImage.height > 0
        else {
            return nil
        }

        let (targetWidth, targetHeight) = PreciseReferenceBucket.v5TargetSize(
            width: cgImage.width,
            height: cgImage.height
        )
        let (scaledWidth, scaledHeight) = PreciseReferenceBucket.coverScaleSize(
            sourceWidth: cgImage.width,
            sourceHeight: cgImage.height,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let hasAlpha = imageHasAlpha(cgImage.alphaInfo)
        let alphaInfo: CGImageAlphaInfo = hasAlpha ? .premultipliedLast : .noneSkipLast
        guard
            let context = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: alphaInfo.rawValue
            )
        else {
            return nil
        }

        context.interpolationQuality = .high
        let offsetX = -Double((scaledWidth - targetWidth) / 2)
        let offsetY = -Double((scaledHeight - targetHeight) / 2)
        context.draw(
            cgImage,
            in: CGRect(
                x: offsetX,
                y: offsetY,
                width: Double(scaledWidth),
                height: Double(scaledHeight)
            )
        )

        guard let outputImage = context.makeImage() else {
            return nil
        }
        return encodePNG(outputImage)
    }

    /// 将重绘源图精确重采样至目标像素尺寸（用于非 64 倍数源图与蒙版像素对齐；尺寸已一致时原样返回）。
    @concurrent
    static func resizeImageToExactDimensions(_ rawData: Data, width: Int, height: Int) async -> Data? {
        guard !rawData.isEmpty, width > 0, height > 0,
            let source = CGImageSourceCreateWithData(rawData as CFData, nil)
        else {
            return nil
        }

        let orientation: Int
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        } else {
            orientation = 1
        }

        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height, 2_048),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary) else {
            return nil
        }
        // 仅当像素宽高已一致且原始字节不含 EXIF 旋转时原样透传；否则必须重新编码以固化旋转后的像素方向
        if cgImage.width == width && cgImage.height == height && orientation == 1 {
            return rawData
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let hasAlpha = imageHasAlpha(cgImage.alphaInfo)
        let alphaInfo: CGImageAlphaInfo = hasAlpha ? .premultipliedLast : .noneSkipLast
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: alphaInfo.rawValue
            )
        else {
            return nil
        }

        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let outputImage = context.makeImage() else {
            return nil
        }
        return encodePNG(outputImage)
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

    private static func imageHasAlpha(_ alphaInfo: CGImageAlphaInfo) -> Bool {
        switch alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        @unknown default:
            return false
        }
    }
}
