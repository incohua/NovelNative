import Foundation
import NovelCore

/// 图库作品的轻量生成参数快照（不含参考图原始字节），用于「生成信息」展示与「同款生成」无损回填。
nonisolated struct GalleryGenerationSnapshot: Codable, Equatable, Sendable {
    var model: NovelImageModel
    /// Furry 模式；旧快照保留字段。
    var furryMode: Bool?
    /// 数据集模式；旧快照缺省该字段时由 `furryMode` 回退推导。
    var datasetMode: PromptDatasetMode?
    /// V5 透明背景生成标记；旧快照缺省按关闭处理。
    var transparentBackground: Bool?
    /// V5 引号自动 `Text:` 文本渲染开关；旧快照缺省按开启（`true`）处理。
    var autoTextRendering: Bool?
    var prompt: String

    var resolvedDatasetMode: PromptDatasetMode {
        if let datasetMode {
            return datasetMode
        }
        return (furryMode ?? false) ? .furry : .standard
    }
    var negativePrompt: String
    var qualityToggle: Bool
    /// 质量词三档预设；旧快照缺省该字段时由 `qualityToggle` 回退推导。
    var qualityTagPreset: QualityTagPreset?
    var ucPreset: UndesiredContentPreset
    var resolution: ResolutionPreset
    var steps: Int
    var scale: Double
    var cfgRescale: Double
    var sampler: ImageSampler
    var noiseSchedule: NoiseSchedule
    var seed: UInt32?
    var smea: Bool
    var smeaDyn: Bool
    var dynamicThresholding: Bool
    var skipCfgAboveSigma: Double?
    var characterPrompts: [CharacterPrompt]
    var autoCharacterPositions: Bool
    var stylePresetID: UUID?
    var stylePresetName: String?
    var stylePresetPrompt: String?

    init(
        params: ImageGenerationParams,
        actualSeed: Int? = nil,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String? = nil
    ) {
        let effectiveModel = ImageGenerationRequest.resolveEffectiveModel(for: params)
        let normalizedModel = Self.normalizedBaseModel(effectiveModel)
        let isV5 = normalizedModel.isV5Family
        let isV5Medium = normalizedModel.isV5Medium
        self.model = normalizedModel
        let effectiveDatasetMode = params.datasetMode.isSupported(by: normalizedModel) ? params.datasetMode : .standard
        // `.furry` 继续仅持久化 `furryMode = true`，避免双字段冗余并保持与历史快照格式完全一致；仅新模式写 `datasetMode`。
        self.datasetMode = effectiveDatasetMode == .background ? .background : nil
        self.furryMode = effectiveDatasetMode == .furry ? true : nil
        self.transparentBackground =
            (normalizedModel.supportsTransparentBackground && params.transparentBackground) ? true : nil
        self.autoTextRendering = (isV5 && !params.autoTextRendering) ? false : nil
        self.prompt = params.prompt
        self.negativePrompt = isV5Medium ? "" : params.negativePrompt
        self.qualityToggle = params.qualityToggle
        self.qualityTagPreset = params.qualityTagPreset
        self.ucPreset = isV5Medium ? .heavy : params.ucPreset
        self.resolution = params.resolution
        self.steps = isV5Medium ? 14 : params.steps
        self.scale = params.scale
        self.cfgRescale = isV5Medium ? 0.0 : params.cfgRescale
        self.sampler = isV5Medium ? .eulerAncestral : params.sampler
        self.noiseSchedule = isV5 ? .karras : params.noiseSchedule
        if let actualSeed, let uintSeed = UInt32(exactly: actualSeed) {
            self.seed = uintSeed
        } else {
            self.seed = params.seed
        }
        self.smea = params.smea
        self.smeaDyn = params.smeaDyn
        self.dynamicThresholding = isV5 ? false : params.dynamicThresholding
        self.skipCfgAboveSigma = isV5 ? nil : params.skipCfgAboveSigma
        self.characterPrompts =
            isV5Medium
            ? params.characterPrompts.map { character in
                var copy = character
                copy.negativePrompt = ""
                return copy
            }
            : params.characterPrompts
        self.autoCharacterPositions = params.autoCharacterPositions
        self.stylePresetID = stylePresetID
        self.stylePresetName = stylePresetName
        self.stylePresetPrompt = stylePresetPrompt
    }

    func toImageGenerationParams(outputFormat: ImageOutputFormat) -> ImageGenerationParams {
        ImageGenerationParams(
            model: model,
            datasetMode: resolvedDatasetMode,
            prompt: prompt,
            negativePrompt: negativePrompt,
            qualityTagPreset: qualityTagPreset ?? (qualityToggle ? .standard : .off),
            ucPreset: ucPreset,
            resolution: resolution,
            steps: steps,
            scale: scale,
            cfgRescale: cfgRescale,
            sampler: sampler,
            noiseSchedule: noiseSchedule,
            seed: seed,
            sampleCount: 1,
            outputFormat: outputFormat,
            smea: smea,
            smeaDyn: smeaDyn,
            dynamicThresholding: dynamicThresholding,
            skipCfgAboveSigma: skipCfgAboveSigma,
            characterPrompts: characterPrompts,
            autoCharacterPositions: autoCharacterPositions,
            transparentBackground: transparentBackground ?? false,
            autoTextRendering: autoTextRendering ?? true
        )
    }

    private static func normalizedBaseModel(_ model: NovelImageModel) -> NovelImageModel {
        switch model {
        case .v5FullInpainting:
            return .v5Full
        case .v5FullMediumInpainting:
            return .v5FullMedium
        case .v45FullInpainting:
            return .v45Full
        case .v45CuratedInpainting:
            return .v45Curated
        default:
            return model
        }
    }
}
