import CoreGraphics
import Testing

@testable import NovelNative

struct GalleryAspectGridMetricsTests {
    @Test(
        "高宽比按边界钳位，尺寸非法时回退 1:1",
        arguments: [
            (832, 1216, 1216.0 / 832.0),
            (1216, 832, 832.0 / 1216.0),
            (1024, 1024, 1.0),
            (640, 1536, 2.4),
            (512, 2048, 2.5),
            (2048, 512, 0.4),
            (0, 1216, 1.0),
            (832, 0, 1.0),
            (-1, -1, 1.0),
        ])
    func heightRatioClampsAndFallsBack(width: Int, height: Int, expected: Double) {
        let ratio = GalleryAspectGridMetrics.heightRatio(width: width, height: height)
        #expect(abs(Double(ratio) - expected) < 0.0001)
        #expect(ratio > 0)
    }

    @Test("列宽扣除格间距后等分")
    func columnWidthSubtractsSpacing() {
        #expect(GalleryAspectGridMetrics.columnWidth(containerWidth: 394, columnCount: 3) == 130)
        #expect(GalleryAspectGridMetrics.columnWidth(containerWidth: 393, columnCount: 1) == 393)
        #expect(GalleryAspectGridMetrics.columnWidth(containerWidth: 0, columnCount: 0) >= 1)
    }

    @Test("缩略图档位按最长边像素吸附标准档位且不超过 1280")
    func thumbnailTierFollowsLongestEdge() {
        let tiers = Set(GalleryImagePipeline.ThumbnailTier.allCases.map(\.pixelSize))
        // 5 列横图：宽 78pt × 3 = 234px，落在 360
        let landscape = GalleryAspectGridMetrics.thumbnailPixelSize(
            columnWidth: 78, heightRatio: 0.68, displayScale: 3
        )
        #expect(landscape == 360)
        // 3 列 2:3 竖图：高约 190pt × 3 = 570px，落在 640
        let portrait3 = GalleryAspectGridMetrics.thumbnailPixelSize(
            columnWidth: 130, heightRatio: 1.46, displayScale: 3
        )
        #expect(portrait3 == 640)
        // 5 列竖图：高约 114pt × 3 = 342px，落在 360
        let portrait5 = GalleryAspectGridMetrics.thumbnailPixelSize(
            columnWidth: 78, heightRatio: 1.46, displayScale: 3
        )
        #expect(portrait5 == 360)
        // 1 列 2:3 竖图：封顶 1280，且所有组合永远落在标准档位内
        for ratio in [0.4, 1.0, 2.5] as [CGFloat] {
            for width in [60, 78, 130, 393] as [CGFloat] {
                let size = GalleryAspectGridMetrics.thumbnailPixelSize(
                    columnWidth: width, heightRatio: ratio, displayScale: 3
                )
                #expect(tiers.contains(size))
                #expect(size <= 1_280)
            }
        }
    }

    @Test("方形网格按短边裁切反推最长边像素，确保 2:3 与 1:2 竖图在 @3x 下不欠采样")
    func squareThumbnailPixelSizeCoversShortEdgeCrop() {
        // 3 列 @3x 格宽 133pt ≈ 399px：
        // 832x1216 (2:3) 需要最长边 399 * (1216/832) ≈ 583px -> 吸附 640（短边 438px >= 399px）
        let portrait3 = GalleryAspectGridMetrics.squareThumbnailPixelSize(
            itemSide: 133, width: 832, height: 1216, displayScale: 3
        )
        #expect(portrait3 == 640)
        #expect(Double(portrait3) * (832.0 / 1216.0) >= 133.0 * 3.0)

        // 704x1472 (约 1:2.09) 需要最长边 399 * 2.09 ≈ 834px -> 吸附 1280（短边 612px >= 399px）
        let tallPortrait3 = GalleryAspectGridMetrics.squareThumbnailPixelSize(
            itemSide: 133, width: 704, height: 1472, displayScale: 3
        )
        #expect(tallPortrait3 == 1_280)
        #expect(Double(tallPortrait3) * (704.0 / 1472.0) >= 133.0 * 3.0)

        // 1 列 @3x 全宽 402pt：封顶 1280
        let singleCol = GalleryAspectGridMetrics.squareThumbnailPixelSize(
            itemSide: 402, width: 832, height: 1216, displayScale: 3
        )
        #expect(singleCol == 1_280)

        // 非法尺寸回退 1:1，3 列 133pt * 3 = 399px -> 640
        let invalidSize = GalleryAspectGridMetrics.squareThumbnailPixelSize(
            itemSide: 133, width: 0, height: 0, displayScale: 3
        )
        #expect(invalidSize == 640)
    }
}
