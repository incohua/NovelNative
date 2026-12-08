import NovelCore
import SwiftUI

/// 统一画风配方封面缩略图：优先展示独立示例图（`recipeImageFiles`），其次兼容旧版图库封面（`galleryImageFiles`），最后回退首张 Vibe 参考图。
struct RecipeCoverThumbnailView: View {
    let preset: StylePreset
    let galleryImageFiles: any GalleryImageFileStore
    let recipeImageFiles: any GalleryImageFileStore
    var maxPixelSize: Int = GalleryImagePipeline.ThumbnailTier.compact.pixelSize
    var fallbackSymbolFont: Font = .body

    var body: some View {
        if let coverFileName = preset.coverImageFileName, !coverFileName.isEmpty {
            GalleryThumbnailView(
                fileName: coverFileName,
                imageFiles: recipeImageFiles,
                maxPixelSize: maxPixelSize
            )
        } else if let thumbnailFileName = preset.thumbnailFileName, !thumbnailFileName.isEmpty {
            GalleryThumbnailView(
                fileName: thumbnailFileName,
                imageFiles: galleryImageFiles,
                maxPixelSize: maxPixelSize
            )
        } else if let vibeFileName = preset.vibeAttachments.first(where: { !$0.imageFileName.isEmpty })?.imageFileName {
            GalleryThumbnailView(
                fileName: vibeFileName,
                imageFiles: recipeImageFiles,
                maxPixelSize: maxPixelSize
            )
        } else {
            Rectangle()
                .fill(Color(.tertiarySystemFill))
                .overlay {
                    Image(systemName: AppSymbols.stylePreset)
                        .font(fallbackSymbolFont)
                        .foregroundStyle(.secondary)
                }
        }
    }
}

#if DEBUG
    #Preview {
        let dependencies = AppDependencies.preview()
        RecipeCoverThumbnailView(
            preset: StylePreset(name: "厚涂夜景", positivePrompt: "artist:wlop, painterly"),
            galleryImageFiles: dependencies.imageFiles,
            recipeImageFiles: dependencies.recipeImageFiles
        )
        .frame(width: 52, height: 68)
        .clipShape(.rect(cornerRadius: 10))
    }
#endif
