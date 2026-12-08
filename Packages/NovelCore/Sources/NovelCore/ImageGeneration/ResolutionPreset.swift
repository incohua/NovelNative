import Foundation

/// 图像尺寸预设或自定义分辨率。
public enum ResolutionPreset: Hashable, Codable, Sendable {
    case smallPortrait
    case smallLandscape
    case smallSquare
    case normalPortrait
    case normalLandscape
    case normalSquare
    case largePortrait
    case largeLandscape
    case largeSquare
    case wallpaperPortrait
    case wallpaperLandscape
    case custom(width: Int, height: Int)

    /// 供 UI 展示的官方标准分辨率预设列表。
    public static let standardPresets: [ResolutionPreset] = [
        .normalPortrait,
        .normalLandscape,
        .normalSquare,
        .largePortrait,
        .largeLandscape,
        .largeSquare,
        .smallPortrait,
        .smallLandscape,
        .smallSquare,
        .wallpaperPortrait,
        .wallpaperLandscape,
    ]

    /// 对应的 `(width, height)` 像素尺寸（按 64 对齐且至少 64×64）。
    public var dimensions: (width: Int, height: Int) {
        switch self {
        case .smallPortrait: return (512, 768)
        case .smallLandscape: return (768, 512)
        case .smallSquare: return (640, 640)
        case .normalPortrait: return (832, 1216)
        case .normalLandscape: return (1216, 832)
        case .normalSquare: return (1024, 1024)
        case .largePortrait: return (1024, 1536)
        case .largeLandscape: return (1536, 1024)
        case .largeSquare: return (1472, 1472)
        case .wallpaperPortrait: return (1088, 1920)
        case .wallpaperLandscape: return (1920, 1088)
        case .custom(let width, let height):
            return (Self.snapToGrid(width), Self.snapToGrid(height))
        }
    }

    /// 优先匹配标准预设尺寸，未命中时返回按 64 网格对齐后的自定义分辨率。
    public static func matching(width: Int, height: Int) -> ResolutionPreset {
        let snappedWidth = snapToGrid(width)
        let snappedHeight = snapToGrid(height)
        if let matched = standardPresets.first(where: {
            let dims = $0.dimensions
            return dims.width == snappedWidth && dims.height == snappedHeight
        }) {
            return matched
        }
        return .custom(width: snappedWidth, height: snappedHeight)
    }

    private static func snapToGrid(_ value: Int) -> Int {
        let clamped = max(64, value)
        return max(64, (clamped / 64) * 64)
    }
}
