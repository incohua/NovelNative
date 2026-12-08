import Foundation

/// 负面提示词预设等级，按所选模型严格对齐官方默认负面提示词与质量增强词。
public enum UndesiredContentPreset: Int, Codable, CaseIterable, Sendable {
    case heavy = 0
    case light = 1
    case furryFocus = 2
    case humanFocus = 3
    case none = -1

    /// 对应 OpenAPI `parameters.tag_hint_uc_preset` 枚举值（0 无、2 Heavy、3 Light、4 Human Focus、5 Furry Focus）。
    public var tagHintUCPreset: Int {
        switch self {
        case .none: return 0
        case .heavy: return 2
        case .light: return 3
        case .humanFocus: return 4
        case .furryFocus: return 5
        }
    }

    /// 从官方元数据 `tag_hint_uc_preset` 还原负面预设档位。
    public init?(tagHintUCPreset: Int) {
        switch tagHintUCPreset {
        case 0: self = .none
        case 2: self = .heavy
        case 3: self = .light
        case 4: self = .humanFocus
        case 5: self = .furryFocus
        default: return nil
        }
    }

    /// 获取指定模型与质量词档位对应的质量增强词。
    public static func qualityTags(
        for model: NovelImageModel,
        preset: QualityTagPreset = .standard
    ) -> String? {
        let effective = preset.resolved(for: model)
        guard effective != .off else { return nil }
        let base = normalizedBase(for: model)
        switch base {
        case .v5Full:
            switch effective {
            case .off:
                return nil
            case .standard:
                return "very aesthetic, masterpiece, no text"
            case .light:
                return "very aesthetic, amazing quality, no text"
            }
        case .v45Full:
            return "location, very aesthetic, masterpiece, no text"
        case .v45Curated:
            return "location, masterpiece, no text, -0.8::feet::, rating:general"
        default:
            return nil
        }
    }

    /// 获取元数据导入时可能匹配的质量词候选（包含当前官方词与历史版本兼容词，按长度降序避免短后缀误截）。
    static func knownQualityTagCandidates(for model: NovelImageModel) -> [(tags: String, preset: QualityTagPreset)] {
        let base = normalizedBase(for: model)
        var candidates: [(tags: String, preset: QualityTagPreset)] = []
        switch base {
        case .v5Full:
            candidates = [
                ("very aesthetic, amazing quality, no text", .light),
                ("very aesthetic, masterpiece, no text", .standard),
            ]
        case .v45Full:
            candidates = [
                ("location, very aesthetic, masterpiece, no text", .standard),
                ("very aesthetic, masterpiece, no text", .standard),
            ]
        case .v45Curated:
            candidates = [
                ("location, masterpiece, no text, -0.8::feet::, rating:general", .standard)
            ]
        default:
            candidates = []
        }
        return candidates.sorted { $0.tags.count > $1.tags.count }
    }

    /// 获取指定模型和预设等级对应的官方负面提示词前缀。
    public func promptPrefix(for model: NovelImageModel) -> String? {
        guard self != .none else { return nil }
        let base = Self.normalizedBase(for: model)
        let presets = Self.ucPresetList(for: base)
        guard let mappedIndex = Self.resolvedPromptIndex(for: self, base: base),
            mappedIndex >= 0,
            mappedIndex < presets.count
        else {
            return nil
        }
        return presets[mappedIndex]
    }

    /// 返回元数据导入剥离所需的全部前缀候选（优先当前官方无 `nsfw,` 前缀，同时向后兼容本 App 旧版含 `nsfw,` 历史图）。
    func metadataPrefixCandidates(for model: NovelImageModel) -> [String] {
        guard let official = promptPrefix(for: model), !official.isEmpty else { return [] }
        let base = Self.normalizedBase(for: model)
        if base == .v5Full || base == .v45Full {
            return ["nsfw, \(official)", official]
        }
        return [official]
    }

    /// 对应 OpenAPI `parameters.ucPreset` 的真实模型序号（V5 为 nil，`.none` 映射到对应模型的无预设档位而非 0）。
    public func wirePresetIndex(for model: NovelImageModel) -> Int? {
        let base = Self.normalizedBase(for: model)
        if base.isV5Family {
            return nil
        }
        let presets = Self.ucPresetList(for: base)
        if self == .none {
            return presets.count
        }
        return Self.resolvedPromptIndex(for: self, base: base) ?? presets.count
    }

    private static func resolvedPromptIndex(
        for preset: UndesiredContentPreset,
        base: NovelImageModel
    ) -> Int? {
        switch base {
        case .v5Full, .v45Full:
            switch preset {
            case .heavy: return 0
            case .light: return 1
            case .furryFocus: return 2
            case .humanFocus: return 3
            case .none: return nil
            }
        case .v45Curated:
            switch preset {
            case .heavy: return 0
            case .light, .furryFocus: return 1
            case .humanFocus: return 2
            case .none: return nil
            }
        default:
            return nil
        }
    }

    private static func normalizedBase(for model: NovelImageModel) -> NovelImageModel {
        switch model {
        case .v5Full, .v5FullInpainting, .v5FullMedium, .v5FullMediumInpainting, .v5Curated:
            return .v5Full
        case .v45Full, .v45FullInpainting:
            return .v45Full
        case .v45Curated, .v45CuratedInpainting:
            return .v45Curated
        default:
            return model
        }
    }

    private static func ucPresetList(for base: NovelImageModel) -> [String] {
        switch base {
        case .v5Full:
            return [
                "lowres, artistic error, film grain, scan artifacts, worst quality, bad quality, jpeg artifacts, very displeasing, chromatic aberration, dithering, halftone, screentone, multiple views, logo, too many watermarks, negative space, blank page",
                "lowres, bad hands, bad anatomy, artistic error, sepia, white haze, worst quality, very displeasing, jpeg artifacts, 0::ai-generated::",
                "{worst quality}, distracting watermark, unfinished, bad quality, {widescreen}, upscale, {sequence}, {{grandfathered content}}, blurred foreground, chromatic aberration, sketch, everyone, [sketch background], simple, [flat colors], ych (character), outline, multiple scenes, [[horror (theme)]], comic",
                "lowres, artistic error, film grain, scan artifacts, worst quality, bad quality, jpeg artifacts, very displeasing, chromatic aberration, dithering, halftone, screentone, multiple views, logo, too many watermarks, negative space, blank page, @_@, mismatched pupils, glowing eyes, bad anatomy",
            ]
        case .v45Full:
            return [
                "lowres, artistic error, film grain, scan artifacts, worst quality, bad quality, jpeg artifacts, very displeasing, chromatic aberration, dithering, halftone, screentone, multiple views, logo, too many watermarks, negative space, blank page",
                "lowres, artistic error, scan artifacts, worst quality, bad quality, jpeg artifacts, multiple views, very displeasing, too many watermarks, negative space, blank page",
                "{worst quality}, distracting watermark, unfinished, bad quality, {widescreen}, upscale, {sequence}, {{grandfathered content}}, blurred foreground, chromatic aberration, sketch, everyone, [sketch background], simple, [flat colors], ych (character), outline, multiple scenes, [[horror (theme)]], comic",
                "lowres, artistic error, film grain, scan artifacts, worst quality, bad quality, jpeg artifacts, very displeasing, chromatic aberration, dithering, halftone, screentone, multiple views, logo, too many watermarks, negative space, blank page, @_@, mismatched pupils, glowing eyes, bad anatomy",
            ]
        case .v45Curated:
            return [
                "blurry, lowres, upscaled, artistic error, film grain, scan artifacts, worst quality, bad quality, jpeg artifacts, very displeasing, chromatic aberration, halftone, multiple views, logo, too many watermarks, negative space, blank page",
                "blurry, lowres, upscaled, artistic error, scan artifacts, jpeg artifacts, logo, too many watermarks, negative space, blank page",
                "blurry, lowres, upscaled, artistic error, film grain, scan artifacts, bad anatomy, bad hands, worst quality, bad quality, jpeg artifacts, very displeasing, chromatic aberration, halftone, multiple views, logo, too many watermarks, @_@, mismatched pupils, glowing eyes, negative space, blank page",
            ]
        default:
            return []
        }
    }
}
