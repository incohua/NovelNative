import CoreTransferable
import Foundation
import UIKit
import UniformTypeIdentifiers

/// 离屏高分辨率并排对比图合成器（将 A/B 两张对比图等高拼接并压印配方标签，用于一键保存或分享）。
nonisolated enum RecipeComparisonCompositeRenderer {
    /// 后台合成并排对比 PNG，限制最长边不超过 `maxOutputWidth` 以防超高分辨率 OOM。
    @concurrent
    static func renderSideBySidePNG(
        result: RecipeComparisonResult,
        maxOutputWidth: CGFloat = 3200
    ) async -> Data? {
        renderSideBySidePNGSync(result: result, maxOutputWidth: maxOutputWidth)
    }

    /// 同步合成并排对比 PNG（像素级 `scale = 1.0`，纯 CoreGraphics 绘制，线程安全）。
    static func renderSideBySidePNGSync(
        result: RecipeComparisonResult,
        maxOutputWidth: CGFloat = 3200
    ) -> Data? {
        // ImageIO 硬件降采样解码：避免两张超分辨率原图全量展开至内存引起 OOM
        let perSideMaxPixel = max(512, Int(maxOutputWidth.rounded()))
        guard
            let cgImageA = DataImageView.decodeCGImage(from: result.sideA.image.data, maxPixelSize: perSideMaxPixel),
            let cgImageB = DataImageView.decodeCGImage(from: result.sideB.image.data, maxPixelSize: perSideMaxPixel)
        else {
            return nil
        }
        let imageA = UIImage(cgImage: cgImageA)
        let imageB = UIImage(cgImage: cgImageB)
        guard imageA.size.width > 0, imageA.size.height > 0,
            imageB.size.width > 0, imageB.size.height > 0
        else {
            return nil
        }

        let targetHeight = max(imageA.size.height, imageB.size.height)
        let rawWidthA = imageA.size.width * (targetHeight / imageA.size.height)
        let rawWidthB = imageB.size.width * (targetHeight / imageB.size.height)

        let outerPadding = max(12, (min(rawWidthA, rawWidthB) * 0.025).rounded())
        let gap = max(8, (outerPadding * 0.75).rounded())
        let headerHeight = max(44, (targetHeight * 0.055).rounded())

        let rawTotalWidth = outerPadding * 2 + rawWidthA + gap + rawWidthB
        let rawTotalHeight = outerPadding * 2 + headerHeight + targetHeight
        let downscale = rawTotalWidth > maxOutputWidth ? (maxOutputWidth / rawTotalWidth) : 1.0

        let canvasWidth = max(2, (rawTotalWidth * downscale).rounded())
        let canvasHeight = max(2, (rawTotalHeight * downscale).rounded())
        let pad = (outerPadding * downscale).rounded()
        let scaledGap = max(4, (gap * downscale).rounded())
        let scaledHeader = max(28, (headerHeight * downscale).rounded())
        let imgHeight = max(1, canvasHeight - pad * 2 - scaledHeader)
        let widthA = max(1, (rawWidthA * downscale).rounded())
        let widthB = max(1, canvasWidth - pad * 2 - scaledGap - widthA)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: canvasWidth, height: canvasHeight),
            format: format
        )

        return renderer.pngData { context in
            let cg = context.cgContext
            cg.setFillColor(UIColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1.0).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))

            let rectA = CGRect(x: pad, y: pad + scaledHeader, width: widthA, height: imgHeight)
            let rectB = CGRect(
                x: pad + widthA + scaledGap,
                y: pad + scaledHeader,
                width: widthB,
                height: imgHeight
            )

            let cornerRadius = max(6, min(20, (min(widthA, imgHeight) * 0.022).rounded()))
            drawRoundedImage(imageA, in: rectA, cornerRadius: cornerRadius, cgContext: cg)
            drawRoundedImage(imageB, in: rectB, cornerRadius: cornerRadius, cgContext: cg)

            let fontSize = max(14, min(32, (scaledHeader * 0.48).rounded()))
            drawLabel(
                "\(result.sideA.slotLabel) · \(result.sideA.presetName)",
                in: CGRect(x: pad, y: pad, width: widthA, height: scaledHeader - 4),
                fontSize: fontSize,
                alignment: .left
            )
            drawLabel(
                "\(result.sideB.slotLabel) · \(result.sideB.presetName)",
                in: CGRect(x: rectB.minX, y: pad, width: widthB, height: scaledHeader - 4),
                fontSize: fontSize,
                alignment: .left
            )
        }
    }

    private static func drawRoundedImage(
        _ image: UIImage,
        in rect: CGRect,
        cornerRadius: CGFloat,
        cgContext: CGContext
    ) {
        cgContext.saveGState()
        let clipPath = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
        clipPath.addClip()
        image.draw(in: rect)
        cgContext.restoreGState()
    }

    private static func drawLabel(
        _ text: String,
        in rect: CGRect,
        fontSize: CGFloat,
        alignment: NSTextAlignment
    ) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = alignment
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: UIColor.white.withAlphaComponent(0.92),
            .paragraphStyle: paragraph,
        ]
        let nsText = text as NSString
        let measured = nsText.boundingRect(
            with: CGSize(width: rect.width, height: rect.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes,
            context: nil
        )
        let drawY = rect.minY + max(0, (rect.height - measured.height) * 0.5)
        let drawRect = CGRect(x: rect.minX, y: drawY, width: rect.width, height: ceil(measured.height))
        nsText.draw(
            with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes, context: nil)
    }
}

/// 供 `ShareLink` 延迟在后台合成并导出并排对比图的 `Transferable` 包装。
nonisolated struct RecipeComparisonShareItem: Transferable, Equatable, Sendable {
    let result: RecipeComparisonResult

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { item in
            let url = try await writeTemporaryExportFile(for: item)
            return SentTransferredFile(url)
        }
    }

    @concurrent
    static func writeTemporaryExportFile(for item: RecipeComparisonShareItem) async throws -> URL {
        guard let pngData = await RecipeComparisonCompositeRenderer.renderSideBySidePNG(result: item.result) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let shareItem = GeneratedImageShareItem(data: pngData, format: .png)
        return try await GeneratedImageShareItem.writeTemporaryExportFile(for: shareItem)
    }
}
