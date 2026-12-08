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
        let basePNGData = try await renderCardSurfacePNG(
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

    @MainActor
    private static func renderCardSurfacePNG(
        title: String,
        coverImageData: Data?,
        vibeCount: Int
    ) throws -> Data {
        let coverUIImage = coverImageData.flatMap(UIImage.init(data:))
        let cardView = RecipeShareCardSurfaceView(
            title: title,
            coverImage: coverUIImage,
            vibeCount: vibeCount
        )
        let renderer = ImageRenderer(content: cardView)
        renderer.scale = 2.0
        guard let image = renderer.uiImage, let pngData = image.pngData(), !pngData.isEmpty else {
            throw RenderError.renderingFailed
        }
        return pngData
    }
}

/// 简洁无冗余文字的配方预览卡视图（仅封面图、标题与可选参考图计数胶囊）。
private struct RecipeShareCardSurfaceView: View {
    let title: String
    let coverImage: UIImage?
    let vibeCount: Int

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 360, height: 480)
                    .clipped()
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.12, green: 0.14, blue: 0.22),
                        Color(red: 0.08, green: 0.09, blue: 0.14),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay {
                    Image(systemName: AppSymbols.stylePreset)
                        .font(.system(size: 72, weight: .light))
                        .foregroundStyle(.white.opacity(0.22))
                }
            }

            LinearGradient(
                colors: [
                    .clear,
                    .black.opacity(0.28),
                    .black.opacity(0.76),
                ],
                startPoint: .center,
                endPoint: .bottom
            )

            HStack(alignment: .bottom, spacing: 10) {
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)

                Spacer(minLength: 8)

                if vibeCount > 0 {
                    Label(vibeCount.formatted(), systemImage: AppSymbols.photoStack)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.2), in: .capsule)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
        .frame(width: 360, height: 480)
        .clipped()
    }
}
