import CoreGraphics
import Foundation

/// 图库网格双指缩放密度档位：对标 iOS 26 原生照片应用，支持大图、标准、高密三档平滑切换。
enum GalleryGridZoomLevel: Int, CaseIterable, Identifiable, Hashable, Sendable {
    /// 大图预览（iPhone 1 列 / iPad 自适应 2 列起）
    case large = 0
    /// 标准密度（iPhone 3 列 / iPad 自适应 4 列起，默认）
    case standard = 1
    /// 高密网格（iPhone 5 列 / iPad 自适应 7 列起）
    case compact = 2

    static let defaultZoomInThreshold: CGFloat = 1.24
    static let defaultZoomOutThreshold: CGFloat = 0.78

    var id: Int { rawValue }

    /// 放大一档（双指张开，单元格变大、列数减少）。
    var zoomedIn: GalleryGridZoomLevel? {
        switch self {
        case .large:
            nil
        case .standard:
            .large
        case .compact:
            .standard
        }
    }

    /// 缩小一档（双指捏合，单元格变密、列数增加）。
    var zoomedOut: GalleryGridZoomLevel? {
        switch self {
        case .large:
            .standard
        case .standard:
            .compact
        case .compact:
            nil
        }
    }

    /// 按可用容器宽度返回当前缩放档位的自适应网格列数（iPhone 1/3/5，iPad 自适应 2/4/7 起）。
    func columnCount(for availableWidth: CGFloat) -> Int {
        let clampedWidth = max(availableWidth, 320)
        switch self {
        case .large:
            return clampedWidth < 500 ? 1 : max(2, Int((clampedWidth / 380).rounded(.down)))
        case .standard:
            return clampedWidth < 500 ? 3 : max(4, Int((clampedWidth / 190).rounded(.down)))
        case .compact:
            return clampedWidth < 500 ? 5 : max(7, Int((clampedWidth / 120).rounded(.down)))
        }
    }

    /// 根据双指捏合比例判断是否跨越档位切换阈值。
    func stepped(
        forPinchScale scale: CGFloat,
        zoomInThreshold: CGFloat = defaultZoomInThreshold,
        zoomOutThreshold: CGFloat = defaultZoomOutThreshold
    ) -> GalleryGridZoomLevel? {
        if scale >= zoomInThreshold {
            return zoomedIn
        }
        if scale <= zoomOutThreshold {
            return zoomedOut
        }
        return nil
    }
}
