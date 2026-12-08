import NovelCore

/// 生成页画幅菜单对应的三档尺寸级别（小 / 标准 / 大）。
enum GenerateSizeTier: Hashable, CaseIterable {
    case small
    case normal
    case large

    var title: String {
        switch self {
        case .small: return String(localized: "小")
        case .normal: return String(localized: "标准")
        case .large: return String(localized: "大")
        }
    }

    var systemImage: String {
        switch self {
        case .small: return AppSymbols.sizeTierSmall
        case .normal: return AppSymbols.sizeTierNormal
        case .large: return AppSymbols.sizeTierLarge
        }
    }

    func preset(for ratio: GenerateAspectRatio) -> ResolutionPreset {
        switch (ratio, self) {
        case (.portrait, .small): return .smallPortrait
        case (.portrait, .normal): return .normalPortrait
        case (.portrait, .large): return .largePortrait
        case (.landscape, .small): return .smallLandscape
        case (.landscape, .normal): return .normalLandscape
        case (.landscape, .large): return .largeLandscape
        case (.square, .small): return .smallSquare
        case (.square, .normal): return .normalSquare
        case (.square, .large): return .largeSquare
        case (.wallpaperPortrait, _): return .wallpaperPortrait
        case (.wallpaperLandscape, _): return .wallpaperLandscape
        }
    }

    func dimensionsText(for ratio: GenerateAspectRatio) -> String {
        let dims = preset(for: ratio).dimensions
        return "\(dims.width)×\(dims.height)"
    }

    static func from(_ preset: ResolutionPreset) -> GenerateSizeTier? {
        switch preset {
        case .smallPortrait, .smallLandscape, .smallSquare:
            return .small
        case .normalPortrait, .normalLandscape, .normalSquare:
            return .normal
        case .largePortrait, .largeLandscape, .largeSquare:
            return .large
        case .wallpaperPortrait, .wallpaperLandscape, .custom:
            return nil
        }
    }
}
