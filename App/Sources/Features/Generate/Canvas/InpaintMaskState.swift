import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 局部重绘蒙版涂抹状态与黑白 PNG 导出器（B3，纯 CoreGraphics + ImageIO，无 UIKit 依赖）。
nonisolated struct InpaintMaskState: Equatable, Sendable {
    private(set) var strokes: [MaskStroke] = []
    private(set) var redoStrokes: [MaskStroke] = []
    /// 是否反选蒙版（开启后未涂抹区域重绘，已涂抹区域保留）。
    var isInverted = false {
        didSet {
            if isInverted != oldValue {
                recomputeHasPaintedRegion()
            }
        }
    }
    /// 增量缓存是否存在有效重绘区域，避免 SwiftUI `body` 每帧主线程同步光栅化 64×64 位图。
    private var cachedHasPaintedRegion = false

    var canUndo: Bool { !strokes.isEmpty }
    var canRedo: Bool { !redoStrokes.isEmpty }

    var hasPaintedRegion: Bool {
        cachedHasPaintedRegion
    }

    mutating func appendStroke(_ stroke: MaskStroke) {
        guard !stroke.points.isEmpty else { return }
        strokes.append(stroke)
        redoStrokes.removeAll()
        recomputeHasPaintedRegion()
    }

    mutating func undo() {
        guard let last = strokes.popLast() else { return }
        redoStrokes.append(last)
        recomputeHasPaintedRegion()
    }

    mutating func redo() {
        guard let restored = redoStrokes.popLast() else { return }
        strokes.append(restored)
        recomputeHasPaintedRegion()
    }

    mutating func clear() {
        strokes.removeAll()
        redoStrokes.removeAll()
        isInverted = false
        cachedHasPaintedRegion = false
    }

    mutating func toggleInverted() {
        isInverted.toggle()
    }

    private mutating func recomputeHasPaintedRegion() {
        if isInverted {
            cachedHasPaintedRegion = true
            return
        }
        guard strokes.contains(where: { !$0.isEraser && !$0.points.isEmpty }) else {
            cachedHasPaintedRegion = false
            return
        }
        guard strokes.contains(where: \.isEraser) else {
            cachedHasPaintedRegion = true
            return
        }
        cachedHasPaintedRegion = hasNonZeroMaskPixel()
    }

    /// 在并发后台线程离屏渲染黑白蒙版 PNG，避免点击「完成」时阻塞主线程。
    @concurrent
    static func renderMaskPNGAsync(
        for state: InpaintMaskState,
        width: Int,
        height: Int
    ) async -> Data? {
        guard state.hasPaintedRegion else { return nil }
        return state.renderMaskPNG(width: width, height: height)
    }

    /// 渲染符合 NovelAI `infill` 要求的黑白蒙版 PNG（黑底保留，白底重绘）。
    ///
    /// - Parameters:
    ///   - cropNormalizedRect: Focused Inpainting 时传入裁切框在原图中的归一化矩形；普通整图重绘为 `nil`。
    ///   - selectionNormalizedRect: Focused Inpainting 时限制仅在用户选区框内输出白色重绘区域（上下文留白保持黑色）。
    func renderMaskPNG(
        width: Int,
        height: Int,
        cropNormalizedRect: CGRect? = nil,
        selectionNormalizedRect: CGRect? = nil
    ) -> Data? {
        let safeW = max(64, width)
        let safeH = max(64, height)
        let colorSpace = CGColorSpaceCreateDeviceGray()

        guard
            let context = CGContext(
                data: nil,
                width: safeW,
                height: safeH,
                bitsPerComponent: 8,
                bytesPerRow: safeW,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else {
            return nil
        }

        let cropRect = cropNormalizedRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let cropW = max(cropRect.width, 1e-6)
        let cropH = max(cropRect.height, 1e-6)

        // 先填充整张画布为保留区（黑）；若有选区裁剪，先裁剪到选区矩形内再应用反选底色与笔触
        context.setFillColor(gray: 0.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: safeW, height: safeH))
        context.translateBy(x: 0, y: CGFloat(safeH))
        context.scaleBy(x: 1.0, y: -1.0)

        if let sel = selectionNormalizedRect {
            let clipRect = CGRect(
                x: ((sel.minX - cropRect.minX) / cropW) * CGFloat(safeW),
                y: ((sel.minY - cropRect.minY) / cropH) * CGFloat(safeH),
                width: (sel.width / cropW) * CGFloat(safeW),
                height: (sel.height / cropH) * CGFloat(safeH)
            )
            context.clip(to: clipRect)
            if isInverted {
                context.setFillColor(gray: 1.0, alpha: 1.0)
                context.fill(clipRect)
            }
        } else if isInverted {
            context.setFillColor(gray: 1.0, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: safeW, height: safeH))
        }

        context.setLineCap(.round)
        context.setLineJoin(.round)

        // 按全图比例映射到裁切画布，保持聚焦模式下画笔粗细与屏幕视觉严格一致
        let virtualFullMinEdge = min(Double(safeW) / cropW, Double(safeH) / cropH)
        for stroke in strokes {
            guard let first = stroke.points.first else { continue }
            let paintWhite = isInverted ? stroke.isEraser : !stroke.isEraser
            let gray: CGFloat = paintWhite ? 1.0 : 0.0
            let pixelWidth = CGFloat(max(2.0, stroke.normalizedLineWidth * virtualFullMinEdge))
            context.setStrokeColor(gray: gray, alpha: 1.0)
            context.setFillColor(gray: gray, alpha: 1.0)
            context.setLineWidth(pixelWidth)

            let mapPoint: (CGPoint) -> CGPoint = { pt in
                CGPoint(
                    x: ((pt.x - cropRect.minX) / cropW) * CGFloat(safeW),
                    y: ((pt.y - cropRect.minY) / cropH) * CGFloat(safeH)
                )
            }

            let start = mapPoint(first)
            if stroke.points.count == 1 {
                let r = pixelWidth / 2.0
                context.fillEllipse(in: CGRect(x: start.x - r, y: start.y - r, width: pixelWidth, height: pixelWidth))
                continue
            }

            context.beginPath()
            context.move(to: start)
            for point in stroke.points.dropFirst() {
                context.addLine(to: mapPoint(point))
            }
            context.strokePath()
        }

        guard let image = context.makeImage() else { return nil }
        let mutableData = CFDataCreateMutable(nil, 0)
        guard let mutableData,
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
        guard CGImageDestinationFinalize(destination) else { return nil }
        return mutableData as Data
    }

    private func hasNonZeroMaskPixel() -> Bool {
        let probeSize = 64
        var pixels = [UInt8](repeating: 0, count: probeSize * probeSize)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let rendered: Bool = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                let context = CGContext(
                    data: baseAddress,
                    width: probeSize,
                    height: probeSize,
                    bitsPerComponent: 8,
                    bytesPerRow: probeSize,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                )
            else {
                return false
            }

            context.setFillColor(gray: 0.0, alpha: 1.0)
            context.fill(CGRect(x: 0, y: 0, width: probeSize, height: probeSize))
            context.translateBy(x: 0, y: CGFloat(probeSize))
            context.scaleBy(x: 1.0, y: -1.0)
            context.setLineCap(.round)
            context.setLineJoin(.round)

            let minEdge = Double(probeSize)
            for stroke in strokes {
                guard let first = stroke.points.first else { continue }
                let gray: CGFloat = stroke.isEraser ? 0.0 : 1.0
                let pixelWidth = CGFloat(max(2.0, stroke.normalizedLineWidth * minEdge))
                context.setStrokeColor(gray: gray, alpha: 1.0)
                context.setFillColor(gray: gray, alpha: 1.0)
                context.setLineWidth(pixelWidth)

                let start = CGPoint(x: first.x * CGFloat(probeSize), y: first.y * CGFloat(probeSize))
                if stroke.points.count == 1 {
                    let r = pixelWidth / 2.0
                    context.fillEllipse(
                        in: CGRect(x: start.x - r, y: start.y - r, width: pixelWidth, height: pixelWidth)
                    )
                    continue
                }

                context.beginPath()
                context.move(to: start)
                for point in stroke.points.dropFirst() {
                    context.addLine(to: CGPoint(x: point.x * CGFloat(probeSize), y: point.y * CGFloat(probeSize)))
                }
                context.strokePath()
            }
            return true
        }
        guard rendered else { return false }
        return pixels.contains { $0 > 0 }
    }
}
