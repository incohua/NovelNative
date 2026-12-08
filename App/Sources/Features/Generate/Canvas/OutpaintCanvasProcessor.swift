import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import NovelCore
import UniformTypeIdentifiers

/// 四向画布外扩（Outpainting）增量边距（单位：像素，按 64 像素网格步进）。
nonisolated struct OutpaintMargins: Equatable, Hashable, Sendable {
    var top: Int
    var bottom: Int
    var left: Int
    var right: Int

    static let zero = OutpaintMargins(top: 0, bottom: 0, left: 0, right: 0)

    init(top: Int = 0, bottom: Int = 0, left: Int = 0, right: Int = 0) {
        self.top = max(0, top)
        self.bottom = max(0, bottom)
        self.left = max(0, left)
        self.right = max(0, right)
    }

    var hasExpansion: Bool {
        top > 0 || bottom > 0 || left > 0 || right > 0
    }
}

/// 画布外扩与涂鸦合成的渲染输出（严格 64 倍数对齐，可直接传入 `infill` 或 `img2img`）。
nonisolated struct OutpaintCanvasResult: Equatable, Sendable {
    let expandedImageData: Data
    let maskImageData: Data
    let width: Int
    let height: Int
}

/// 基于 `CoreGraphics` + `CoreImage` + `ImageIO` 的画布外扩（Outpainting）与 PencilKit 涂鸦合成处理器。
///
/// 严格将输出宽高对齐至 64 倍数、单边钳制在 `[512, 2048]` 且总像素不超过 NovelAI `3,145,728` 上限，
/// 避免生成非法尺寸或全图超限导致服务端报错与内存峰值过高。
nonisolated enum OutpaintCanvasProcessor {
    static let gridAlignment = 64
    static let minSide = 512
    static let maxSide = 2_048
    static let maxOutputPixels = MaxEnhanceGeometry.maxOutputPixels
    /// 外扩边界处向原图内缩 4px 过渡，避免重绘边缘产生生硬硬切线。
    private static let maskOverlapPixels = 4
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    /// 将任意像素边长吸附到 `[512, 2048]` 内的最近 64 倍数。
    static func alignedDimension(_ raw: Int) -> Int {
        let clamped = min(max(raw, minSide), maxSide)
        let rounded = ((clamped + gridAlignment / 2) / gridAlignment) * gridAlignment
        return min(max(rounded, minSide), maxSide)
    }

    /// 将二维画布尺寸按 64 网格对齐，并同时满足单边 `[512, 2048]` 与总像素 `<= 3,145,728` 约束。
    static func alignedCanvasSize(width rawWidth: Int, height rawHeight: Int) -> (width: Int, height: Int) {
        var scaledW = Double(max(1, rawWidth))
        var scaledH = Double(max(1, rawHeight))

        // 小图在未触顶前提下尽量等比抬升，减少因强制钳制到 512 引发的画幅比例畸变
        let minEdge = min(scaledW, scaledH)
        if minEdge < Double(minSide) {
            let upScale = Double(minSide) / minEdge
            scaledW *= upScale
            scaledH *= upScale
        }

        let maxEdge = max(scaledW, scaledH)
        if maxEdge > Double(maxSide) {
            let sideScale = Double(maxSide) / maxEdge
            scaledW *= sideScale
            scaledH *= sideScale
        }

        let area = scaledW * scaledH
        if area > Double(maxOutputPixels) {
            let areaScale = sqrt(Double(maxOutputPixels) / area)
            scaledW *= areaScale
            scaledH *= areaScale
        }

        var w = alignedDimension(Int(scaledW.rounded()))
        var h = alignedDimension(Int(scaledH.rounded()))

        if w * h > maxOutputPixels {
            let floorScale = sqrt(Double(maxOutputPixels) / Double(w * h))
            w = max(minSide, (Int(floor(Double(w) * floorScale)) / gridAlignment) * gridAlignment)
            h = max(minSide, (Int(floor(Double(h) * floorScale)) / gridAlignment) * gridAlignment)
            while w * h > maxOutputPixels && (w > minSide || h > minSide) {
                if w >= h && w > minSide {
                    w -= gridAlignment
                } else if h > minSide {
                    h -= gridAlignment
                } else {
                    break
                }
            }
        }
        return (w, h)
    }

    /// 计算原图叠加上下左右外扩边距并按 64 网格与总像素上限规整后的目标画布尺寸。
    static func alignedOutpaintSize(
        sourceWidth: Int,
        sourceHeight: Int,
        margins: OutpaintMargins
    ) -> (width: Int, height: Int) {
        let rawWidth = max(1, sourceWidth) + margins.left + margins.right
        let rawHeight = max(1, sourceHeight) + margins.top + margins.bottom
        return alignedCanvasSize(width: rawWidth, height: rawHeight)
    }

    /// 计算居中 aspect-fit 绘制矩形（与 SwiftUI `contentMode: .fit` 完全对齐，避免非 64 倍数底图笔迹偏移）。
    static func aspectFitRect(
        imageWidth: Int,
        imageHeight: Int,
        in canvasRect: CGRect
    ) -> CGRect {
        guard imageWidth > 0, imageHeight > 0, canvasRect.width > 0, canvasRect.height > 0 else {
            return canvasRect
        }
        let scale = min(
            canvasRect.width / CGFloat(imageWidth),
            canvasRect.height / CGFloat(imageHeight)
        )
        let drawW = CGFloat(imageWidth) * scale
        let drawH = CGFloat(imageHeight) * scale
        return CGRect(
            x: canvasRect.minX + (canvasRect.width - drawW) * 0.5,
            y: canvasRect.minY + (canvasRect.height - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
    }

    /// 执行画布外扩：返回与目标尺寸严格一致的「扩展源图 PNG」与「外扩区域白色蒙版 PNG」。
    static func expandCanvas(
        sourceImageData: Data,
        margins: OutpaintMargins
    ) -> OutpaintCanvasResult? {
        guard let sourceImage = DataImageView.decodeCGImage(from: sourceImageData, maxPixelSize: maxSide) else {
            return nil
        }
        let srcW = sourceImage.width
        let srcH = sourceImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        let target = alignedOutpaintSize(sourceWidth: srcW, sourceHeight: srcH, margins: margins)
        let dstW = target.width
        let dstH = target.height

        // 若总需求尺寸超过单边上限 2048，则等比微缩原图与边距以完整容纳全部外扩方向
        let rawW = CGFloat(srcW + margins.left + margins.right)
        let rawH = CGFloat(srcH + margins.top + margins.bottom)
        let fitScale = min(1.0, min(CGFloat(dstW) / rawW, CGFloat(dstH) / rawH))

        let scaledSrcW = max(1, Int((CGFloat(srcW) * fitScale).rounded()))
        let scaledSrcH = max(1, Int((CGFloat(srcH) * fitScale).rounded()))
        let scaledLeft = Int((CGFloat(margins.left) * fitScale).rounded())
        let scaledRight = Int((CGFloat(margins.right) * fitScale).rounded())
        let scaledTop = Int((CGFloat(margins.top) * fitScale).rounded())
        let scaledBottom = Int((CGFloat(margins.bottom) * fitScale).rounded())

        // 对齐残差平均分摊到左右/上下，保持原图相对位置符合预期
        let extraX = max(0, dstW - (scaledSrcW + scaledLeft + scaledRight))
        let extraY = max(0, dstH - (scaledSrcH + scaledTop + scaledBottom))
        let originX = min(max(0, scaledLeft + extraX / 2), max(0, dstW - scaledSrcW))
        let originTopY = min(max(0, scaledTop + extraY / 2), max(0, dstH - scaledSrcH))
        // CoreGraphics 原点在左下角
        let cgOriginY = dstH - originTopY - scaledSrcH
        let sourceRect = CGRect(x: originX, y: cgOriginY, width: scaledSrcW, height: scaledSrcH)

        guard
            let expandedData = renderExpandedSourcePNG(
                source: sourceImage,
                canvasWidth: dstW,
                canvasHeight: dstH,
                sourceRect: sourceRect
            ),
            let maskData = renderOutpaintMaskPNG(
                canvasWidth: dstW,
                canvasHeight: dstH,
                preservedRect: sourceRect,
                margins: margins
            )
        else {
            return nil
        }

        return OutpaintCanvasResult(
            expandedImageData: expandedData,
            maskImageData: maskData,
            width: dstW,
            height: dstH
        )
    }

    /// 将 PencilKit 矢量绘制结果合成至严格 64 倍数对齐的 PNG（支持新建空白白底涂鸦或底图叠加草图）。
    static func renderSketchComposite(
        targetWidth: Int,
        targetHeight: Int,
        backgroundImageData: Data?,
        drawingImage: CGImage?
    ) -> Data? {
        autoreleasepool {
            let aligned = alignedCanvasSize(width: targetWidth, height: targetHeight)
            let width = aligned.width
            let height = aligned.height
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard
                let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                )
            else {
                return nil
            }

            let canvasRect = CGRect(x: 0, y: 0, width: width, height: height)
            context.interpolationQuality = .high
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(canvasRect)

            if let backgroundImageData,
                let bgImage = DataImageView.decodeCGImage(from: backgroundImageData, maxPixelSize: maxSide)
            {
                let drawRect = aspectFitRect(
                    imageWidth: bgImage.width,
                    imageHeight: bgImage.height,
                    in: canvasRect
                )
                context.draw(bgImage, in: drawRect)
            }
            if let drawingImage {
                context.draw(drawingImage, in: canvasRect)
            }

            guard let outputImage = context.makeImage() else { return nil }
            return encodePNG(outputImage)
        }
    }

    /// 从 PencilKit 笔迹提取非透明区域，利用 CoreImage `CIMorphologyMaximum` 膨胀 4px 后输出严格同尺寸黑白蒙版 PNG。
    static func renderSketchMask(
        targetWidth: Int,
        targetHeight: Int,
        drawingImage: CGImage
    ) -> Data? {
        autoreleasepool {
            let aligned = alignedCanvasSize(width: targetWidth, height: targetHeight)
            let width = aligned.width
            let height = aligned.height
            let canvasRect = CGRect(x: 0, y: 0, width: width, height: height)

            // 单缓冲区提取 alpha 并原地二值化，避免多份大数组叠加内存峰值
            var maskBytes = [UInt8](repeating: 0, count: width * height)
            guard
                let alphaCtx = CGContext(
                    data: &maskBytes,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width,
                    space: nil,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)
                )
            else {
                return nil
            }
            alphaCtx.setBlendMode(.copy)
            alphaCtx.draw(drawingImage, in: canvasRect)

            var hasPainted = false
            for index in 0..<(width * height) {
                if maskBytes[index] > 12 {
                    maskBytes[index] = 255
                    hasPainted = true
                } else {
                    maskBytes[index] = 0
                }
            }
            guard hasPainted else { return nil }

            let graySpace = CGColorSpaceCreateDeviceGray()
            guard
                let binaryCtx = CGContext(
                    data: &maskBytes,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width,
                    space: graySpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                ),
                let binaryImage = binaryCtx.makeImage()
            else {
                return nil
            }

            let ciMask = CIImage(cgImage: binaryImage)
                .clampedToExtent()
                .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 4.0])
                .cropped(to: canvasRect)

            let finalImage: CGImage
            if let dilated = sharedCIContext.createCGImage(
                ciMask,
                from: canvasRect,
                format: .L8,
                colorSpace: graySpace
            ) {
                finalImage = dilated
            } else {
                finalImage = binaryImage
            }
            return encodePNG(finalImage)
        }
    }

    // MARK: - Helpers

    private static func renderExpandedSourcePNG(
        source: CGImage,
        canvasWidth: Int,
        canvasHeight: Int,
        sourceRect: CGRect
    ) -> Data? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard
            let context = CGContext(
                data: nil,
                width: canvasWidth,
                height: canvasHeight,
                bitsPerComponent: 8,
                bytesPerRow: canvasWidth * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        else {
            return nil
        }

        let fullRect = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
        context.interpolationQuality = .high
        // 先以等比拉满的柔化底图铺底，再叠绘清晰原图，大幅降低外扩区域色调断层
        context.draw(source, in: fullRect)
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.35))
        context.fill(fullRect)
        context.draw(source, in: sourceRect)

        guard let outputImage = context.makeImage() else { return nil }
        return encodePNG(outputImage)
    }

    private static func renderOutpaintMaskPNG(
        canvasWidth: Int,
        canvasHeight: Int,
        preservedRect: CGRect,
        margins: OutpaintMargins
    ) -> Data? {
        let graySpace = CGColorSpaceCreateDeviceGray()
        guard
            let context = CGContext(
                data: nil,
                width: canvasWidth,
                height: canvasHeight,
                bitsPerComponent: 8,
                bytesPerRow: canvasWidth,
                space: graySpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
            )
        else {
            return nil
        }

        // 外扩区域全白（255，待重绘），原图保留区域涂黑（0，保留不变）
        context.setFillColor(gray: 1.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))

        let insetLeft: CGFloat = margins.left > 0 ? CGFloat(maskOverlapPixels) : 0
        let insetRight: CGFloat = margins.right > 0 ? CGFloat(maskOverlapPixels) : 0
        let insetTop: CGFloat = margins.top > 0 ? CGFloat(maskOverlapPixels) : 0
        let insetBottom: CGFloat = margins.bottom > 0 ? CGFloat(maskOverlapPixels) : 0

        let insetRect = CGRect(
            x: preservedRect.minX + insetLeft,
            y: preservedRect.minY + insetBottom,
            width: max(1, preservedRect.width - insetLeft - insetRight),
            height: max(1, preservedRect.height - insetTop - insetBottom)
        )
        context.setFillColor(gray: 0.0, alpha: 1.0)
        context.fill(insetRect)

        guard let maskImage = context.makeImage() else { return nil }
        return encodePNG(maskImage)
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
