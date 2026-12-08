import NovelCore

/// 各生成参数枚举的简洁界面显示名称。
enum NovelParameterLabels {
    static func modelTitle(_ model: NovelImageModel) -> String {
        switch model {
        case .v45Full, .v45FullInpainting:
            return "V4.5 Full"
        case .v45Curated, .v45CuratedInpainting:
            return "V4.5 Curated"
        case .v5Full, .v5FullInpainting, .v5FullMedium, .v5FullMediumInpainting:
            return "V5 Full"
        case .v5Curated:
            return "V5 Curated"
        case .custom(let identifier):
            return identifier
        }
    }

    static func datasetModeTitle(_ mode: PromptDatasetMode) -> String {
        switch mode {
        case .standard:
            return "Anime"
        case .furry:
            return "Furry"
        case .background:
            return "Background"
        }
    }

    /// 带强度与模式的完整模型名，用于生成信息与无障碍标签。
    static func fullModelTitle(_ model: NovelImageModel, datasetMode: PromptDatasetMode) -> String {
        var parts = [modelTitle(model)]
        if model.isV5Medium { parts.append("Medium") }
        switch datasetMode {
        case .standard:
            break
        case .furry:
            parts.append("Furry")
        case .background:
            parts.append("Background")
        }
        return parts.joined(separator: " · ")
    }

    /// 兼容旧调用方的完整模型名便捷重载。
    static func fullModelTitle(_ model: NovelImageModel, furryMode: Bool) -> String {
        fullModelTitle(model, datasetMode: furryMode ? .furry : .standard)
    }

    static func resolutionShortRatio(_ preset: ResolutionPreset) -> String {
        switch preset {
        case .smallPortrait, .normalPortrait, .largePortrait:
            return "2:3"
        case .smallSquare, .normalSquare, .largeSquare:
            return "1:1"
        case .smallLandscape, .normalLandscape, .largeLandscape:
            return "3:2"
        case .wallpaperPortrait:
            return "9:16"
        case .wallpaperLandscape:
            return "16:9"
        case .custom:
            return String(localized: "自定义")
        }
    }

    static func resolutionTitle(_ preset: ResolutionPreset) -> String {
        let (w, h) = preset.dimensions
        return "\(resolutionShortRatio(preset)) · \(w)×\(h)"
    }

    static func resolutionSizeLabel(_ preset: ResolutionPreset) -> String {
        switch preset {
        case .smallPortrait, .smallLandscape, .smallSquare:
            return String(localized: "小")
        case .normalPortrait, .normalLandscape, .normalSquare:
            return String(localized: "标准")
        case .largePortrait, .largeLandscape, .largeSquare:
            return String(localized: "大")
        case .wallpaperPortrait, .wallpaperLandscape:
            return String(localized: "壁纸")
        case .custom:
            let (w, h) = preset.dimensions
            return "\(w)×\(h)"
        }
    }

    static func resolutionCompactLabel(_ preset: ResolutionPreset) -> String {
        switch preset {
        case .custom:
            let (w, h) = preset.dimensions
            return "\(w)×\(h)"
        default:
            return "\(resolutionShortRatio(preset)) \(resolutionSizeLabel(preset))"
        }
    }

    /// 底栏画幅胶囊使用的极简标签：标准档与壁纸直显比例（`2:3` / `9:16`），仅非默认大小档位追加紧凑后缀。
    static func resolutionPillLabel(_ preset: ResolutionPreset) -> String {
        switch preset {
        case .normalPortrait, .normalLandscape, .normalSquare,
            .wallpaperPortrait, .wallpaperLandscape:
            return resolutionShortRatio(preset)
        case .smallPortrait, .smallLandscape, .smallSquare,
            .largePortrait, .largeLandscape, .largeSquare:
            return "\(resolutionShortRatio(preset)) · \(resolutionSizeLabel(preset))"
        case .custom:
            let (w, h) = preset.dimensions
            return "\(w)×\(h)"
        }
    }

    static let primaryModels: [NovelImageModel] = [
        .v5Full,
        .v5Curated,
        .v45Full,
        .v45Curated,
    ]

    static func samplerTitle(_ sampler: ImageSampler) -> String {
        switch sampler {
        case .euler:
            return "Euler"
        case .eulerAncestral:
            return "Euler Ancestral"
        case .dpmpp2SAncestral:
            return "DPM++ 2S Ancestral"
        case .dpmpp2M:
            return "DPM++ 2M"
        case .dpmppSDE:
            return "DPM++ SDE"
        case .dpmpp2MSDE:
            return "DPM++ 2M SDE"
        case .ddimV3:
            return "DDIM"
        }
    }

    static func scheduleTitle(_ schedule: NoiseSchedule) -> String {
        switch schedule {
        case .native:
            return "Native"
        case .karras:
            return "Karras"
        case .exponential:
            return "Exponential"
        case .polyexponential:
            return "Polyexponential"
        }
    }

    static func ucPresetTitle(_ preset: UndesiredContentPreset) -> String {
        switch preset {
        case .heavy:
            return "Heavy"
        case .light:
            return "Light"
        case .furryFocus:
            return "Furry"
        case .humanFocus:
            return "Human"
        case .none:
            return String(localized: "无")
        }
    }

    static func qualityTagPresetTitle(_ preset: QualityTagPreset) -> String {
        switch preset {
        case .off:
            return String(localized: "关闭")
        case .standard:
            return String(localized: "标准")
        case .light:
            return String(localized: "轻量")
        }
    }

    static func directorEmotionTitle(_ emotion: DirectorEmotion) -> String {
        switch emotion {
        case .neutral: return String(localized: "平静")
        case .happy: return String(localized: "开心")
        case .sad: return String(localized: "伤心")
        case .angry: return String(localized: "生气")
        case .scared: return String(localized: "害怕")
        case .surprised: return String(localized: "惊讶")
        case .tired: return String(localized: "疲惫")
        case .excited: return String(localized: "兴奋")
        case .nervous: return String(localized: "紧张")
        case .thinking: return String(localized: "思考")
        case .confused: return String(localized: "困惑")
        case .shy: return String(localized: "害羞")
        case .disgusted: return String(localized: "厌恶")
        case .smug: return String(localized: "得意")
        case .bored: return String(localized: "无聊")
        case .laughing: return String(localized: "大笑")
        case .irritated: return String(localized: "烦躁")
        case .aroused: return String(localized: "迷离")
        case .embarrassed: return String(localized: "窘迫")
        case .worried: return String(localized: "担忧")
        case .love: return String(localized: "爱慕")
        case .determined: return String(localized: "坚定")
        case .hurt: return String(localized: "委屈")
        case .playful: return String(localized: "调皮")
        }
    }

    static func generatedImageVariantTitle(_ variant: GeneratedImageVariant) -> String {
        switch variant {
        case .masked:
            return String(localized: "遮罩")
        case .generated:
            return String(localized: "生成")
        case .blend:
            return String(localized: "融合")
        }
    }

    static func preciseReferenceCategoryTitle(_ category: DirectorReference.BaseCategory) -> String {
        switch category {
        case .character:
            return String(localized: "角色")
        case .characterAndStyle:
            return String(localized: "角色与画风")
        case .style:
            return String(localized: "画风")
        case .costume:
            return String(localized: "服装")
        }
    }
}
