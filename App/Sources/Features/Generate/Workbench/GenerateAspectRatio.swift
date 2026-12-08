import NovelCore

/// 生成页画幅菜单支持的预设比例分组。
enum GenerateAspectRatio: Hashable, CaseIterable {
    case portrait
    case landscape
    case square
    case wallpaperPortrait
    case wallpaperLandscape

    static let primaryCases: [GenerateAspectRatio] = [.portrait, .square, .landscape]
    static let wallpaperCases: [GenerateAspectRatio] = [.wallpaperPortrait, .wallpaperLandscape]

    var shortLabel: String {
        switch self {
        case .portrait: return "2:3"
        case .landscape: return "3:2"
        case .square: return "1:1"
        case .wallpaperPortrait: return "9:16"
        case .wallpaperLandscape: return "16:9"
        }
    }

    var systemImage: String {
        switch self {
        case .portrait:
            return AppSymbols.aspectPortrait
        case .landscape:
            return AppSymbols.aspectLandscape
        case .square:
            return AppSymbols.aspectSquare
        case .wallpaperPortrait:
            return AppSymbols.aspectWallpaperPortrait
        case .wallpaperLandscape:
            return AppSymbols.aspectWallpaperLandscape
        }
    }

    var supportsSizeTiers: Bool {
        switch self {
        case .portrait, .landscape, .square:
            return true
        case .wallpaperPortrait, .wallpaperLandscape:
            return false
        }
    }

    static func from(_ preset: ResolutionPreset) -> GenerateAspectRatio? {
        switch preset {
        case .smallPortrait, .normalPortrait, .largePortrait:
            return .portrait
        case .smallLandscape, .normalLandscape, .largeLandscape:
            return .landscape
        case .smallSquare, .normalSquare, .largeSquare:
            return .square
        case .wallpaperPortrait:
            return .wallpaperPortrait
        case .wallpaperLandscape:
            return .wallpaperLandscape
        case .custom:
            return nil
        }
    }
}
