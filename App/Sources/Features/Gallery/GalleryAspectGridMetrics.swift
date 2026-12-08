import CoreGraphics
import Foundation

/// 图库「原比例网格」的纯计算：宽高比钳位、列宽与缩略图像素档位，供瀑布流委托与单测共用。
enum GalleryAspectGridMetrics {
    /// 单元格高 / 宽 的允许范围：超长竖图或超宽横图按边界裁切，避免出现极端细长的格子。
    static let heightRatioRange: ClosedRange<CGFloat> = 0.4...2.5

    /// 与方形网格一致的格间距。
    static let spacing: CGFloat = 2

    /// 返回钳位后的「高 / 宽」；尺寸缺失或非法时按 1:1 处理。
    static func heightRatio(width: Int, height: Int) -> CGFloat {
        guard width > 0, height > 0 else { return 1 }
        let ratio = CGFloat(height) / CGFloat(width)
        return min(max(ratio, heightRatioRange.lowerBound), heightRatioRange.upperBound)
    }

    /// 在给定容器宽度与列数下的单列宽度（不含左右内边距，网格为全出血）。
    static func columnWidth(containerWidth: CGFloat, columnCount: Int) -> CGFloat {
        let count = max(1, columnCount)
        return max(1, (containerWidth - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// 按单元格最长边的实际像素数选取缩略图档位：吸附到标准档位且不超过 `.large`，
    /// 避免竖图偏糊、横图过大，也避免产生非标准缓存键。
    static func thumbnailPixelSize(columnWidth: CGFloat, heightRatio: CGFloat, displayScale: CGFloat) -> Int {
        let longestEdge = columnWidth * max(1, heightRatio)
        let requested = Int((longestEdge * max(1, displayScale)).rounded(.up))
        let tier = GalleryImagePipeline.normalizedThumbnailPixelSize(for: requested)
        return min(tier, GalleryImagePipeline.ThumbnailTier.large.pixelSize)
    }

    /// 方形网格采用 `.scaleAspectFill`，由原图短边铺满格宽；
    /// 因此按「格宽 × 钳位长短边比 × 屏幕倍率」计算所需最长边像素并吸附到标准档位（封顶 `.large`），
    /// 避免 2:3 / 1:2 竖图在 @3x 屏幕上因按最长边降采样导致短边欠采样发糊。
    static func squareThumbnailPixelSize(
        itemSide: CGFloat,
        width: Int,
        height: Int,
        displayScale: CGFloat
    ) -> Int {
        let clampedLongOverShort: CGFloat
        if width > 0, height > 0 {
            let raw = CGFloat(max(width, height)) / CGFloat(min(width, height))
            clampedLongOverShort = min(raw, heightRatioRange.upperBound)
        } else {
            clampedLongOverShort = 1
        }
        let longestEdge = max(1, itemSide) * clampedLongOverShort
        let requested = Int((longestEdge * max(1, displayScale)).rounded(.up))
        let tier = GalleryImagePipeline.normalizedThumbnailPixelSize(for: requested)
        return min(tier, GalleryImagePipeline.ThumbnailTier.large.pixelSize)
    }
}
