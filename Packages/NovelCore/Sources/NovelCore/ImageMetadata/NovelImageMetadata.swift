import Foundation

/// 从 NovelAI 原图（PNG 文本块、WebP EXIF 或 Alpha 通道隐写）解析出的完整生成元数据。
public struct NovelImageMetadata: Equatable, Sendable {
    public var source: NovelImageMetadataSource
    public var software: String?
    public var sourceModelTag: String?
    public var width: Int?
    public var height: Int?
    public var model: NovelImageModel
    public var datasetMode: PromptDatasetMode
    /// 向后兼容的 Furry 模式布尔视图。
    public var furryMode: Bool {
        get { datasetMode == .furry }
        set {
            if newValue {
                datasetMode = .furry
            } else if datasetMode == .furry {
                datasetMode = .standard
            }
        }
    }
    public var transparentBackground: Bool
    public var prompt: String
    public var negativePrompt: String
    public var qualityTagPreset: QualityTagPreset
    public var ucPreset: UndesiredContentPreset

    /// 向后兼容的质量词开关视图（`true` 对应 `.standard`，`false` 对应 `.off`）。
    public var qualityToggle: Bool {
        get { qualityTagPreset.isEnabled }
        set { qualityTagPreset = newValue ? .standard : .off }
    }
    public var resolution: ResolutionPreset
    public var steps: Int
    public var scale: Double
    public var cfgRescale: Double
    public var sampler: ImageSampler
    public var noiseSchedule: NoiseSchedule
    public var seed: UInt32?
    public var smea: Bool
    public var smeaDyn: Bool
    public var dynamicThresholding: Bool
    public var skipCfgAboveSigma: Double?
    public var characterPrompts: [CharacterPrompt]
    public var autoCharacterPositions: Bool
    /// 原图元数据内嵌的预编码 Vibe 向量列表（解析自 `reference_image_multiple` 等官方字段）。
    public var vibeReferences: [VibeReference]
    /// 原图元数据中记录的多 Vibe 强度自动归一化开关。
    public var normalizeVibeStrength: Bool

    public init(
        source: NovelImageMetadataSource,
        software: String? = nil,
        sourceModelTag: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        model: NovelImageModel = .v45Full,
        furryMode: Bool = false,
        datasetMode: PromptDatasetMode? = nil,
        transparentBackground: Bool = false,
        prompt: String,
        negativePrompt: String = "",
        qualityToggle: Bool = true,
        qualityTagPreset: QualityTagPreset? = nil,
        ucPreset: UndesiredContentPreset = .heavy,
        resolution: ResolutionPreset = .normalPortrait,
        steps: Int = 28,
        scale: Double = 5.0,
        cfgRescale: Double = 0.0,
        sampler: ImageSampler = .eulerAncestral,
        noiseSchedule: NoiseSchedule = .karras,
        seed: UInt32? = nil,
        smea: Bool = false,
        smeaDyn: Bool = false,
        dynamicThresholding: Bool = false,
        skipCfgAboveSigma: Double? = nil,
        characterPrompts: [CharacterPrompt] = [],
        autoCharacterPositions: Bool = false,
        vibeReferences: [VibeReference] = [],
        normalizeVibeStrength: Bool = false
    ) {
        self.source = source
        self.software = software
        self.sourceModelTag = sourceModelTag
        self.width = width
        self.height = height
        self.model = model
        self.datasetMode = datasetMode ?? (furryMode ? .furry : .standard)
        self.transparentBackground = transparentBackground
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        self.qualityTagPreset = qualityTagPreset ?? (qualityToggle ? .standard : .off)
        self.ucPreset = ucPreset
        self.resolution = resolution
        self.steps = max(1, steps)
        self.scale = scale
        self.cfgRescale = cfgRescale
        self.sampler = sampler
        self.noiseSchedule = noiseSchedule
        self.seed = seed
        self.smea = smea
        self.smeaDyn = smeaDyn
        self.dynamicThresholding = dynamicThresholding
        self.skipCfgAboveSigma = skipCfgAboveSigma
        self.characterPrompts = characterPrompts
        self.autoCharacterPositions = autoCharacterPositions
        self.vibeReferences = vibeReferences
        self.normalizeVibeStrength = normalizeVibeStrength
    }

    /// 转换为可直接套用于生图页的 `ImageGenerationParams`。
    public func toImageGenerationParams(outputFormat: ImageOutputFormat = .png) -> ImageGenerationParams {
        ImageGenerationParams(
            model: model,
            datasetMode: datasetMode,
            prompt: prompt,
            negativePrompt: negativePrompt,
            qualityTagPreset: qualityTagPreset,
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
            vibeReferences: vibeReferences,
            normalizeVibeStrength: normalizeVibeStrength,
            transparentBackground: transparentBackground
        )
    }
}
