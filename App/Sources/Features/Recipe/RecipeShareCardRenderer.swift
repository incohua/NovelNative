import Foundation
import NovelCore
import SwiftUI
import UIKit

/// 渲染简洁的 PNG 配方分享卡并将完整 `RecipeCardPayload`（含无外框封面与 0-Anlas 预编码 Vibe）写入压缩 `iTXt` 块。
nonisolated enum RecipeShareCardRenderer {
    private static let maxVibeCount = VibeReference.maxCount

    enum RenderError: Error, Sendable {
        case renderingFailed
        case encodingFailed(VibeTransferError)
    }

    /// 组装配方载荷、渲染视觉分享卡 PNG 并嵌入 `"NovelNativeRecipe"` 块。
    @concurrent
    static func buildRecipeCardPNG(
        for preset: StylePreset,
        galleryImageFiles: any GalleryImageFileStore,
        recipeImageFiles: any GalleryImageFileStore
    ) async throws -> Data {
        let rawCoverData = loadCoverImageData(
            for: preset,
            galleryImageFiles: galleryImageFiles,
            recipeImageFiles: recipeImageFiles
        )
        let normalizedCoverData: Data?
        if let rawCoverData, !rawCoverData.isEmpty {
            normalizedCoverData = await ReferenceImageNormalizer.normalizePickedImageData(
                rawCoverData,
                maxPixelDimension: 512
            )
        } else {
            normalizedCoverData = nil
        }

        let vibeEntries = await buildVibeEntries(
            for: preset,
            recipeImageFiles: recipeImageFiles
        )

        let payload = RecipeCardPayload(
            name: preset.name,
            positivePrompt: preset.positivePrompt,
            negativePrompt: preset.negativePrompt,
            coverImageBase64: normalizedCoverData?.base64EncodedString(),
            vibes: vibeEntries
        )

        let cardPreviewImageData = normalizedCoverData ?? rawCoverData
        let basePNGData = try renderCardSurfacePNG(
            title: preset.name,
            coverImageData: cardPreviewImageData,
            vibeCount: vibeEntries.count
        )

        do throws(VibeTransferError) {
            return try RecipePNGCardCodec.embed(payload, intoPNG: basePNGData)
        } catch {
            throw RenderError.encodingFailed(error)
        }
    }

    /// 从配方中收集全部可用于官方 `.naiv4vibe` / `.naiv4vibebundle` 导出的预编码文件。
    @concurrent
    static func loadExportableVibeFiles(
        for preset: StylePreset,
        recipeImageFiles: any GalleryImageFileStore
    ) async -> [VibeTransferFile] {
        var files: [VibeTransferFile] = []
        files.reserveCapacity(preset.vibeAttachments.count)

        for attachment in preset.vibeAttachments {
            guard let preencodedFileName = attachment.preencodedFileName,
                !preencodedFileName.isEmpty,
                let rawData = try? recipeImageFiles.loadImageData(fileName: preencodedFileName),
                let document = try? VibeTransferDocument.decode(from: rawData),
                var vibeFile = document.files.first
            else {
                continue
            }

            if vibeFile.thumbnail == nil,
                !attachment.imageFileName.isEmpty,
                let imageData = try? recipeImageFiles.loadImageData(fileName: attachment.imageFileName),
                let thumb = await ReferenceImageNormalizer.normalizePickedImageData(
                    imageData,
                    maxPixelDimension: 256
                ),
                let stripped = vibeFile.strippedToEncodingOnly(thumbnailData: thumb)
            {
                vibeFile = stripped
            } else if let stripped = vibeFile.strippedToEncodingOnly() {
                vibeFile = stripped
            }

            if vibeFile.name == nil {
                vibeFile.name = attachment.displayName ?? preset.name
            }
            var info = vibeFile.importInfo ?? VibeTransferFile.ImportInfo()
            info.strength = attachment.strength
            info.informationExtracted = attachment.informationExtracted
            vibeFile.importInfo = info
            files.append(vibeFile)
        }

        return files
    }

    private static func loadCoverImageData(
        for preset: StylePreset,
        galleryImageFiles: any GalleryImageFileStore,
        recipeImageFiles: any GalleryImageFileStore
    ) -> Data? {
        if let coverFileName = preset.coverImageFileName,
            !coverFileName.isEmpty,
            let data = try? recipeImageFiles.loadImageData(fileName: coverFileName),
            !data.isEmpty
        {
            return data
        }
        if let thumbnailFileName = preset.thumbnailFileName,
            !thumbnailFileName.isEmpty,
            let data = try? galleryImageFiles.loadImageData(fileName: thumbnailFileName),
            !data.isEmpty
        {
            return data
        }
        if let vibeImageName = preset.vibeAttachments.first(where: { !$0.imageFileName.isEmpty })?.imageFileName,
            let data = try? recipeImageFiles.loadImageData(fileName: vibeImageName),
            !data.isEmpty
        {
            return data
        }
        return nil
    }

    private static func buildVibeEntries(
        for preset: StylePreset,
        recipeImageFiles: any GalleryImageFileStore
    ) async -> [RecipeCardVibeEntry] {
        var entries: [RecipeCardVibeEntry] = []
        entries.reserveCapacity(preset.vibeAttachments.count)

        let rawVibeCount = min(preset.vibeAttachments.count, maxVibeCount)
        let imageOnlyMaxPixelDimension: Int =
            if rawVibeCount > 8 {
                384
            } else if rawVibeCount > 4 {
                512
            } else {
                768
            }

        for attachment in preset.vibeAttachments.prefix(maxVibeCount) {
            if let preencodedFileName = attachment.preencodedFileName,
                !preencodedFileName.isEmpty,
                let raw = try? recipeImageFiles.loadImageData(fileName: preencodedFileName),
                let doc = try? VibeTransferDocument.decode(from: raw),
                var vibeFile = doc.files.first
            {
                let thumbData: Data?
                if vibeFile.thumbnail == nil,
                    !attachment.imageFileName.isEmpty,
                    let imageBytes = try? recipeImageFiles.loadImageData(fileName: attachment.imageFileName)
                {
                    thumbData = await ReferenceImageNormalizer.normalizePickedImageData(
                        imageBytes,
                        maxPixelDimension: 256
                    )
                } else {
                    thumbData = nil
                }
                if let stripped = vibeFile.strippedToEncodingOnly(thumbnailData: thumbData) {
                    vibeFile = stripped
                }
                if vibeFile.name == nil {
                    vibeFile.name = attachment.displayName
                }
                entries.append(
                    RecipeCardVibeEntry(
                        strength: attachment.strength,
                        informationExtracted: attachment.informationExtracted,
                        vibeFile: vibeFile
                    )
                )
            } else if !attachment.imageFileName.isEmpty,
                let rawImage = try? recipeImageFiles.loadImageData(fileName: attachment.imageFileName),
                let compactImage = await ReferenceImageNormalizer.normalizePickedImageData(
                    rawImage,
                    maxPixelDimension: imageOnlyMaxPixelDimension
                ),
                let imageOnlyFile = VibeTransferFile.makeImageOnly(
                    imageData: compactImage,
                    strength: attachment.strength,
                    informationExtracted: attachment.informationExtracted,
                    name: attachment.displayName
                )
            {
                entries.append(
                    RecipeCardVibeEntry(
                        strength: attachment.strength,
                        informationExtracted: attachment.informationExtracted,
                        vibeFile: imageOnlyFile
                    )
                )
            }
        }

        return entries
    }

    /// 纯后台线程 CoreGraphics 离屏渲染分享卡底图（零主线程阻塞，经 ImageIO 硬件降采样解码防峰值内存暴涨）。
    private static func renderCardSurfacePNG(
        title: String,
        coverImageData: Data?,
        vibeCount: Int
    ) throws -> Data {
        let cardSize = CGSize(width: 360, height: 480)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: cardSize, format: format)

        let coverCGImage = coverImageData.flatMap {
            DataImageView.decodeCGImage(from: $0, maxPixelSize: 960)
        }

        let pngData = renderer.pngData { context in
            let cg = context.cgContext
            let rect = CGRect(origin: .zero, size: cardSize)

            if let coverCGImage {
                let imageSize = CGSize(width: coverCGImage.width, height: coverCGImage.height)
                let fillScale = max(rect.width / max(1, imageSize.width), rect.height / max(1, imageSize.height))
                let drawSize = CGSize(width: imageSize.width * fillScale, height: imageSize.height * fillScale)
                let drawRect = CGRect(
                    x: (rect.width - drawSize.width) * 0.5,
                    y: (rect.height - drawSize.height) * 0.5,
                    width: drawSize.width,
                    height: drawSize.height
                )
                UIImage(cgImage: coverCGImage).draw(in: drawRect)
            } else {
                let bgColors =
                    [
                        UIColor(red: 0.12, green: 0.14, blue: 0.22, alpha: 1.0).cgColor,
                        UIColor(red: 0.08, green: 0.09, blue: 0.14, alpha: 1.0).cgColor,
                    ] as CFArray
                if let gradient = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: bgColors,
                    locations: [0, 1]
                ) {
                    cg.drawLinearGradient(
                        gradient,
                        start: .zero,
                        end: CGPoint(x: rect.width, y: rect.height),
                        options: []
                    )
                }
                let symbolConfig = UIImage.SymbolConfiguration(pointSize: 64, weight: .light)
                if let symbol = UIImage(systemName: AppSymbols.stylePreset, withConfiguration: symbolConfig)?
                    .withTintColor(UIColor.white.withAlphaComponent(0.22), renderingMode: .alwaysOriginal)
                {
                    let symSize = symbol.size
                    symbol.draw(
                        in: CGRect(
                            x: (rect.width - symSize.width) * 0.5,
                            y: (rect.height - symSize.height) * 0.5,
                            width: symSize.width,
                            height: symSize.height
                        )
                    )
                }
            }

            let scrimColors =
                [
                    UIColor.clear.cgColor,
                    UIColor.black.withAlphaComponent(0.28).cgColor,
                    UIColor.black.withAlphaComponent(0.76).cgColor,
                ] as CFArray
            if let scrim = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: scrimColors,
                locations: [0.0, 0.52, 1.0]
            ) {
                cg.drawLinearGradient(
                    scrim,
                    start: CGPoint(x: 0, y: rect.height * 0.5),
                    end: CGPoint(x: 0, y: rect.height),
                    options: []
                )
            }

            let horizontalInset: CGFloat = 22
            let bottomY = rect.height - 22
            var badgeWidth: CGFloat = 0

            if vibeCount > 0 {
                let countText = vibeCount.formatted()
                let badgeFont = UIFont.monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
                let badgeAttrs: [NSAttributedString.Key: Any] = [
                    .font: badgeFont,
                    .foregroundColor: UIColor.white,
                ]
                let textSize = (countText as NSString).size(withAttributes: badgeAttrs)
                let iconConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                let iconImage = UIImage(systemName: AppSymbols.photoStack, withConfiguration: iconConfig)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
                let iconWidth = iconImage?.size.width ?? 0
                let iconGap: CGFloat = iconWidth > 0 ? 5 : 0
                let pillWidth = iconWidth + iconGap + textSize.width + 20
                let pillHeight = max(28, textSize.height + 10)
                let pillRect = CGRect(
                    x: rect.width - horizontalInset - pillWidth,
                    y: bottomY - pillHeight,
                    width: pillWidth,
                    height: pillHeight
                )
                UIColor.white.withAlphaComponent(0.20).setFill()
                UIBezierPath(roundedRect: pillRect, cornerRadius: pillHeight * 0.5).fill()

                var cursorX = pillRect.minX + 10
                if let iconImage {
                    iconImage.draw(
                        in: CGRect(
                            x: cursorX,
                            y: pillRect.midY - iconImage.size.height * 0.5,
                            width: iconImage.size.width,
                            height: iconImage.size.height
                        )
                    )
                    cursorX += iconWidth + iconGap
                }
                (countText as NSString).draw(
                    at: CGPoint(x: cursorX, y: pillRect.midY - textSize.height * 0.5),
                    withAttributes: badgeAttrs
                )
                badgeWidth = pillWidth + 10
            }

            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayTitle = trimmedTitle.isEmpty ? String(localized: "未命名配方") : trimmedTitle
            let titleWidth = max(60, rect.width - horizontalInset * 2 - badgeWidth)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
            ]
            let measuredTitle = (displayTitle as NSString).boundingRect(
                with: CGSize(width: titleWidth, height: 58),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: titleAttrs,
                context: nil
            )
            let titleHeight = min(58, ceil(measuredTitle.height))
            (displayTitle as NSString).draw(
                in: CGRect(
                    x: horizontalInset,
                    y: bottomY - titleHeight,
                    width: titleWidth,
                    height: titleHeight
                ),
                withAttributes: titleAttrs
            )
        }

        guard !pngData.isEmpty else {
            throw RenderError.renderingFailed
        }
        return pngData
    }
}
