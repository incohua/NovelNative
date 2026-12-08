import Foundation
import NovelCore
import Nuke
import Testing
import UIKit

@testable import NovelNative

@MainActor
@Suite("GalleryImagePipeline")
struct GalleryImagePipelineTests {
    private static func makeSyntheticPNG(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.pngData { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    @Test("内存缓存预算按设备物理内存自适应并在 48–160 MB 上下界收敛")
    func adaptiveMemoryCacheBudgetBounds() {
        let mb = 1_024 * 1_024
        let gb: UInt64 = 1_024 * 1_024 * 1_024

        let lowDevice = GalleryImagePipeline.memoryCacheBudget(forPhysicalMemory: 2 * gb)
        let ram4GB = GalleryImagePipeline.memoryCacheBudget(forPhysicalMemory: 4 * gb)
        let ram6GB = GalleryImagePipeline.memoryCacheBudget(forPhysicalMemory: 6 * gb)
        let ram8GB = GalleryImagePipeline.memoryCacheBudget(forPhysicalMemory: 8 * gb)
        let ram16GB = GalleryImagePipeline.memoryCacheBudget(forPhysicalMemory: 16 * gb)

        #expect(lowDevice.costLimitBytes == 48 * mb)
        #expect(lowDevice.countLimit == 160)
        #expect(ram4GB.costLimitBytes > lowDevice.costLimitBytes)
        #expect(ram4GB.costLimitBytes < ram6GB.costLimitBytes)
        #expect(ram6GB.costLimitBytes < ram8GB.costLimitBytes)
        #expect(ram8GB.costLimitBytes == 160 * mb)
        #expect(ram8GB.countLimit == 400)
        #expect(ram16GB.costLimitBytes == 160 * mb)
        #expect(ram16GB.countLimit == 400)
    }

    @Test("缩略图档位按网格缩放级别选档并向标准档位收敛")
    func thumbnailTierNormalization() {
        #expect(GalleryImagePipeline.thumbnailPixelSize(for: .compact) == 360)
        #expect(GalleryImagePipeline.thumbnailPixelSize(for: .standard) == 640)
        #expect(GalleryImagePipeline.thumbnailPixelSize(for: .large) == 1_280)

        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 20) == 80)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 80) == 80)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 160) == 360)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 360) == 360)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 400) == 640)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 640) == 640)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 900) == 1_280)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 1_280) == 1_280)
        #expect(GalleryImagePipeline.normalizedThumbnailPixelSize(for: 1_600) == 1_600)
    }

    @Test("DataImageView 请求按 maxPixelSize 区分缓存键并支持硬件降采样")
    func dataImageRequestCacheKeysAndDownsampling() async throws {
        let pngData = Self.makeSyntheticPNG(width: 1200, height: 800)
        let smallRequest = DataImageView.makeRequest(data: pngData, maxPixelSize: 240)
        let fullRequest = DataImageView.makeRequest(
            data: pngData,
            maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
        )
        let sameFullRequest = DataImageView.makeRequest(
            data: pngData,
            maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
        )

        let cache = GalleryImagePipeline.shared.cache
        let smallKey = cache.makeImageCacheKey(for: smallRequest)
        let fullKey = cache.makeImageCacheKey(for: fullRequest)
        let sameFullKey = cache.makeImageCacheKey(for: sameFullRequest)

        #expect(smallKey != fullKey)
        #expect(fullKey == sameFullKey)

        let smallImage = try await GalleryImagePipeline.shared.image(for: smallRequest)
        let pixelWidth = Int((smallImage.size.width * smallImage.scale).rounded())
        let pixelHeight = Int((smallImage.size.height * smallImage.scale).rounded())
        #expect(max(pixelWidth, pixelHeight) <= 240)

        let fullImage = try await GalleryImagePipeline.shared.image(for: fullRequest)
        let fullMaxEdge = Int((max(fullImage.size.width, fullImage.size.height) * fullImage.scale).rounded())
        #expect(fullMaxEdge == 1200)
        #expect(cache[sameFullRequest] != nil)

        cache.removeCachedImage(for: smallRequest, caches: [.all])
        cache.removeCachedImage(for: fullRequest, caches: [.all])
    }

    @Test("removeCachedImages 同时清理内存缓存与磁盘缩略图缓存，且自动跟踪新增档位")
    func removeCachedImagesClearsMemoryAndDiskCaches() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "GalleryImagePipelineTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileStore = ApplicationSupportImageFileStore(directoryURL: tempDir)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dataCache = try DataCache(name: "com.incohua.novelnative.tests.\(UUID().uuidString)")
        defer { dataCache.removeAll() }

        var config = ImagePipeline.Configuration()
        let testImageCache = ImageCache(costLimit: 16 * 1_024 * 1_024, countLimit: 64)
        testImageCache.entryCostLimit = 0.35
        config.imageCache = testImageCache
        config.dataCache = dataCache
        config.dataCachePolicy = .storeEncodedImages
        let pipeline = ImagePipeline(configuration: config)

        let fileName = "sample-\(UUID().uuidString).png"
        let pngData = Self.makeSyntheticPNG(width: 900, height: 600)
        try fileStore.saveImageData(pngData, fileName: fileName)

        let customSize = 1_500
        let request = GalleryImagePipeline.thumbnailRequest(
            fileName: fileName,
            imageFiles: fileStore,
            maxPixelSize: customSize
        )
        #expect(GalleryImagePipeline.trackedThumbnailPixelSizesSnapshot().contains(customSize))

        let decoded = try await pipeline.image(for: request)
        pipeline.cache.storeCachedImage(ImageContainer(image: decoded), for: request, caches: [.all])
        dataCache.flush()
        #expect(pipeline.cache[request] != nil)
        #expect(pipeline.cache.containsData(for: request))

        GalleryImagePipeline.removeCachedImages(
            for: [fileName],
            imageFiles: fileStore,
            pipeline: pipeline
        )
        dataCache.flush()
        #expect(pipeline.cache[request] == nil)
        #expect(!pipeline.cache.containsData(for: request))
    }
}
