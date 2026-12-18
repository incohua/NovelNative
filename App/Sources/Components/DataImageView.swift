import CoreGraphics
import Foundation
import ImageIO
import Nuke
import NukeUI
import SwiftUI

/// 基于 `kean/Nuke`（`GalleryImagePipeline`）的异步缓存图像字节展示组件与 ImageIO 纯工具集。
struct DataImageView: View {
    let data: Data
    var contentMode: ContentMode = .fit
    var maxPixelSize: Int? = GalleryImagePipeline.defaultFullImageMaxPixelSize
    var showsTransparencyCheckerboard = true

    var body: some View {
        if data.isEmpty {
            placeholderView
        } else {
            let fingerprint = Self.fingerprint(for: data)
            let request = Self.makeRequest(
                data: data,
                maxPixelSize: maxPixelSize,
                precomputedFingerprint: fingerprint
            )
            if let cached = GalleryImagePipeline.shared.cache[request] {
                renderedImage(cached.image, cacheKey: fingerprint)
            } else {
                LazyImage(request: request) { state in
                    if let uiImage = state.imageContainer?.image {
                        renderedImage(uiImage, cacheKey: fingerprint)
                    } else if let image = state.image {
                        image
                            .resizable()
                            .aspectRatio(contentMode: contentMode)
                    } else {
                        placeholderView
                    }
                }
                .pipeline(GalleryImagePipeline.shared)
            }
        }
    }

    @ViewBuilder
    private func renderedImage(_ uiImage: UIImage, cacheKey: String) -> some View {
        Image(uiImage: uiImage)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .background {
                if showsTransparencyCheckerboard {
                    AsyncTransparencyCheckerboardBackdrop(image: uiImage, cacheKey: cacheKey)
                }
            }
    }

    private var placeholderView: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                Image(systemName: AppSymbols.photo)
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
    }

    /// 构造带统一采样指纹与 ImageIO 降采样约束的 Nuke 内存请求（供 `DataImageView` 与 `ZoomableImageView` 共用，避免双份解码）。
    static func makeRequest(
        data: Data,
        maxPixelSize: Int? = GalleryImagePipeline.defaultFullImageMaxPixelSize,
        precomputedFingerprint: String? = nil
    ) -> ImageRequest {
        let payload = data
        let resolvedID = precomputedFingerprint ?? Self.fingerprint(for: payload)
        var request = ImageRequest(
            id: resolvedID,
            data: { payload },
            options: [.disableDiskCache]
        )
        if let maxPixelSize, maxPixelSize > 0 {
            let target = max(64, maxPixelSize)
            request.thumbnail = ImageRequest.ThumbnailOptions(maxPixelSize: Float(target))
        }
        return request
    }

    nonisolated static func fingerprint(for data: Data) -> String {
        let count = data.count
        var hasher = Hasher()
        hasher.combine(count)
        let sampleLength = 64
        if count <= sampleLength * 3 {
            hasher.combine(data)
        } else {
            let headEnd = data.index(data.startIndex, offsetBy: sampleLength)
            let midStart = data.index(data.startIndex, offsetBy: (count - sampleLength) / 2)
            let midEnd = data.index(midStart, offsetBy: sampleLength)
            let tailStart = data.index(data.endIndex, offsetBy: -sampleLength)
            hasher.combine(data[..<headEnd])
            hasher.combine(data[midStart..<midEnd])
            hasher.combine(data[tailStart...])
        }
        return "data-\(count)-\(hasher.finalize())"
    }

    nonisolated static func decodeCGImage(from data: Data, maxPixelSize: Int? = nil) -> CGImage? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        if let maxPixelSize, maxPixelSize > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateImageAtIndex(source, 0, decodeOptions as CFDictionary)
    }

    nonisolated static func pixelDimensions(from data: Data) -> (width: Int, height: Int)? {
        guard !data.isEmpty,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0,
            height > 0
        else {
            return nil
        }
        // EXIF 方向 5~8（90°/270° 旋转）需互换逻辑宽高，与 `kCGImageSourceCreateThumbnailWithTransform` 保持一致
        if let rawOrientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value,
            (5...8).contains(rawOrientation)
        {
            return (height, width)
        }
        return (width, height)
    }
}

/// 异步透明棋盘格底纹：命中 O(1) 缓存或无 alpha 通道时零任务直出，未命中时后台采样避免阻塞主线程。
struct AsyncTransparencyCheckerboardBackdrop: View {
    let image: UIImage
    let cacheKey: String

    @State private var detectedTransparency: Bool?

    private var hasCachedOrSkippedAlpha: Bool? {
        guard let cgImage = image.cgImage else { return false }
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            return ImageTransparencyDetector.cachedTransparency(for: cacheKey)
        }
    }

    var body: some View {
        let shouldShow = hasCachedOrSkippedAlpha ?? detectedTransparency ?? false
        Group {
            if shouldShow {
                TransparencyCheckerboardView()
            } else {
                Color.clear
            }
        }
        .task(id: cacheKey) {
            if let fast = hasCachedOrSkippedAlpha {
                detectedTransparency = fast
                return
            }
            guard let cgImage = image.cgImage else {
                detectedTransparency = false
                return
            }
            let result = await ImageTransparencyDetector.detectMeaningfulTransparency(
                in: cgImage,
                cacheKey: cacheKey
            )
            guard !Task.isCancelled else { return }
            detectedTransparency = result
        }
    }
}

#Preview {
    DataImageView(data: Data())
        .frame(width: 180, height: 240)
        .clipShape(.rect(cornerRadius: 16))
}
