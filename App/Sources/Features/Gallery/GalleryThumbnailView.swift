import Foundation
import NovelCore
import Nuke
import NukeUI
import SwiftUI

/// 供辅助面板与附件胶囊复用的轻量缩略图组件：
/// 直接使用单一 `LazyImage` + `GalleryImagePipeline.thumbnailRequest`，避免 `_ConditionalContent` 结构切换闪烁。
struct GalleryThumbnailView: View, Equatable {
    let fileName: String
    let imageFiles: any GalleryImageFileStore
    var maxPixelSize: Int = GalleryImagePipeline.defaultThumbnailMaxPixelSize
    var contentMode: ContentMode = .fill

    static func == (lhs: GalleryThumbnailView, rhs: GalleryThumbnailView) -> Bool {
        lhs.fileName == rhs.fileName
            && lhs.maxPixelSize == rhs.maxPixelSize
            && lhs.contentMode == rhs.contentMode
    }

    var body: some View {
        LazyImage(
            request: GalleryImagePipeline.thumbnailRequest(
                fileName: fileName,
                imageFiles: imageFiles,
                maxPixelSize: maxPixelSize
            )
        ) { state in
            if let uiImage = state.imageContainer?.image {
                let hasAlpha = ImageTransparencyDetector.hasMeaningfulTransparency(
                    in: uiImage,
                    cacheKey: "gallery-thumb-\(fileName)"
                )
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .background {
                        if hasAlpha {
                            TransparencyCheckerboardView()
                        }
                    }
            } else if let image = state.image {
                image
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: AppSymbols.photo)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .pipeline(GalleryImagePipeline.shared)
    }
}

#if DEBUG
    #Preview {
        let dependencies = AppDependencies.preview()
        GalleryThumbnailView(
            fileName: "preview.png",
            imageFiles: dependencies.imageFiles
        )
        .frame(width: 120, height: 164)
        .clipShape(.rect(cornerRadius: 12))
    }
#endif
