import CoreGraphics
import Foundation
import NovelCore
import Nuke
import Synchronization
import UIKit

/// 图库与预览共享的高性能 Nuke 图像管线：
/// 1) 内存缓存按设备物理内存自适应收敛（48–160 MB / 160–400 项），兼顾 4GB/6GB 机型与大图流畅翻页；
/// 2) 384 MB 持久化 `DataCache`（`.storeEncodedImages`），并收敛缩略图档位（80 / 360 / 640 / 1280 px）；
/// 3) 统一采用 ImageIO `ThumbnailOptions` 直接降采样，避免全尺寸中间位图峰值，并在删图/清空时同步清理内存与磁盘双层缓存。
enum GalleryImagePipeline {
    /// 收敛后的标准缩略图像素档位，兼顾 @3x 屏幕竖图短边裁切锐度并减少磁盘缓存碎片。
    enum ThumbnailTier: Int, CaseIterable, Sendable {
        /// 20×20pt 小圆点徽章
        case micro = 80
        /// 配方/参考图列表小预览、5 列高密度网格
        case compact = 360
        /// 3 列标准图库网格（覆盖 @3x 下 2:3 竖图短边填满）
        case standard = 640
        /// 1–2 列大图图库网格与平板宽格
        case large = 1_280

        var pixelSize: Int { rawValue }
    }

    struct MemoryCacheBudget: Equatable, Sendable {
        let costLimitBytes: Int
        let countLimit: Int
    }

    static let defaultThumbnailMaxPixelSize = ThumbnailTier.standard.pixelSize
    static let defaultFullImageMaxPixelSize = 2_560
    static let diskCacheSizeLimitBytes = 384 * 1_024 * 1_024

    private static let minMemoryCostLimitBytes = 48 * 1_024 * 1_024
    private static let maxMemoryCostLimitBytes = 160 * 1_024 * 1_024
    private static let minMemoryCountLimit = 160
    private static let maxMemoryCountLimit = 400

    private static let trackedThumbnailSizes = Mutex<Set<Int>>(
        Set(ThumbnailTier.allCases.map(\.pixelSize))
    )

    static let shared: ImagePipeline = {
        let budget = memoryCacheBudget(forPhysicalMemory: ProcessInfo.processInfo.physicalMemory)
        let imageCache = ImageCache(costLimit: budget.costLimitBytes, countLimit: budget.countLimit)
        imageCache.ttl = nil
        imageCache.entryCostLimit = 0.35

        let dataCache: DataCache?
        if let cache = try? DataCache(name: "com.incohua.novelnative.thumbnails") {
            cache.sizeLimit = diskCacheSizeLimitBytes
            dataCache = cache
        } else {
            dataCache = nil
        }

        var config = ImagePipeline.Configuration()
        config.imageCache = imageCache
        config.dataCache = dataCache
        config.dataCachePolicy = .storeEncodedImages
        config.isDecompressionEnabled = true
        config.isProgressiveDecodingEnabled = false
        return ImagePipeline(configuration: config)
    }()

    /// 按设备物理内存计算内存缓存预算：约占物理内存 2%，钳位在 48 MB–160 MB 之间，避免 4GB/6GB 设备峰值过高。
    static func memoryCacheBudget(forPhysicalMemory physicalMemoryBytes: UInt64) -> MemoryCacheBudget {
        let proportional = physicalMemoryBytes / 50
        let clampedBytes = min(
            UInt64(maxMemoryCostLimitBytes),
            max(UInt64(minMemoryCostLimitBytes), proportional)
        )
        let costLimit = Int(clampedBytes)
        let ratio =
            Double(costLimit - minMemoryCostLimitBytes)
            / Double(maxMemoryCostLimitBytes - minMemoryCostLimitBytes)
        let countLimit =
            minMemoryCountLimit
            + Int((Double(maxMemoryCountLimit - minMemoryCountLimit) * ratio).rounded())
        return MemoryCacheBudget(costLimitBytes: costLimit, countLimit: countLimit)
    }

    /// 按图库网格缩放档位选择最匹配的缩略图像素上限，避免 5 列高密网格按 520px 冗余解码。
    static func thumbnailPixelSize(for zoomLevel: GalleryGridZoomLevel) -> Int {
        switch zoomLevel {
        case .compact:
            ThumbnailTier.compact.pixelSize
        case .standard:
            ThumbnailTier.standard.pixelSize
        case .large:
            ThumbnailTier.large.pixelSize
        }
    }

    /// 将请求的缩略图尺寸归档到覆盖该尺寸的最小标准档位，减少磁盘缓存碎片；超出最大标准档位时保留原值并自动纳入清理跟踪。
    static func normalizedThumbnailPixelSize(for requested: Int) -> Int {
        let clamped = max(64, requested)
        for tier in ThumbnailTier.allCases where clamped <= tier.pixelSize {
            return tier.pixelSize
        }
        return clamped
    }

    /// 当前已登记的全部缩略图像素档位快照（供删图双层缓存清理与跨模块复用）。
    static func trackedThumbnailPixelSizesSnapshot() -> [Int] {
        trackedThumbnailSizes.withLock { Array($0).sorted() }
    }

    private static func recordTrackedThumbnailPixelSize(_ pixelSize: Int) {
        trackedThumbnailSizes.withLock { _ = $0.insert(pixelSize) }
    }

    static func thumbnailRequest(
        fileName: String,
        imageFiles: any GalleryImageFileStore,
        maxPixelSize: Int = defaultThumbnailMaxPixelSize
    ) -> ImageRequest {
        let target = normalizedThumbnailPixelSize(for: maxPixelSize)
        recordTrackedThumbnailPixelSize(target)
        var request: ImageRequest
        if let fileURL = imageFiles.expectedImageFileURL(fileName: fileName) {
            request = ImageRequest(url: fileURL)
        } else {
            request = ImageRequest(
                id: "gallery-thumb-\(fileName)-\(target)",
                data: {
                    try imageFiles.loadImageData(fileName: fileName)
                },
                options: [.disableDiskCache]
            )
        }
        request.thumbnail = ImageRequest.ThumbnailOptions(maxPixelSize: Float(target))
        return request
    }

    static func fullImageRequest(
        fileName: String,
        imageFiles: any GalleryImageFileStore,
        maxPixelSize: Int = defaultFullImageMaxPixelSize
    ) -> ImageRequest {
        let target = max(256, maxPixelSize)
        var request: ImageRequest
        if let fileURL = imageFiles.expectedImageFileURL(fileName: fileName) {
            request = ImageRequest(
                url: fileURL,
                options: [.disableDiskCache]
            )
        } else {
            request = ImageRequest(
                id: "gallery-full-\(fileName)-\(target)",
                data: {
                    try imageFiles.loadImageData(fileName: fileName)
                },
                options: [.disableDiskCache]
            )
        }
        request.thumbnail = ImageRequest.ThumbnailOptions(maxPixelSize: Float(target))
        return request
    }

    /// 按清晰度从高到低在内存缓存中查找最合适的已解码缩略图，供灯箱首帧零闪烁占位使用。
    static func cachedBestThumbnail(
        for fileName: String,
        imageFiles: any GalleryImageFileStore
    ) -> UIImage? {
        let preferredTiers: [ThumbnailTier] = [.large, .standard, .compact]
        let cache = shared.cache
        for tier in preferredTiers {
            let request = thumbnailRequest(
                fileName: fileName,
                imageFiles: imageFiles,
                maxPixelSize: tier.pixelSize
            )
            if let cached = cache[request] {
                return cached.image
            }
        }
        return nil
    }

    /// 同步清理指定原图在内存缓存与磁盘 `DataCache` 中的全部缩略图档位及高清缓存。
    static func removeCachedImages(
        for fileNames: [String],
        imageFiles: any GalleryImageFileStore,
        pipeline: ImagePipeline = shared
    ) {
        let cache = pipeline.cache
        let sizes = trackedThumbnailPixelSizesSnapshot()
        for fileName in fileNames {
            for pixelSize in sizes {
                let thumbRequest = thumbnailRequest(
                    fileName: fileName,
                    imageFiles: imageFiles,
                    maxPixelSize: pixelSize
                )
                cache.removeCachedImage(for: thumbRequest, caches: [.all])
            }
            let fullRequest = fullImageRequest(fileName: fileName, imageFiles: imageFiles)
            cache.removeCachedImage(for: fullRequest, caches: [.all])
        }
    }

    /// 清空全部内存与磁盘缩略图缓存。
    static func clearAllCaches(pipeline: ImagePipeline = shared) {
        pipeline.cache.removeAll(caches: [.all])
    }
}
