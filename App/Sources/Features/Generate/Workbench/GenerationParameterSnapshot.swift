import Foundation
import NovelCore

/// 首页生成工作台可持久化的参数快照（不含提示词正文、多角色文案、临时参考图与种子数字）。
/// 字段声明与编码顺序严格对齐参数面板四分组（采样核心 → 批次 → 采样细节 → 画布与默认增强），保证保存与恢复不打乱组织结构。
nonisolated struct GenerationParameterSnapshot: Codable, Equatable, Sendable {
    var model: NovelImageModel
    var datasetMode: PromptDatasetMode
    var scale: Double
    var steps: Int
    var sampleCount: Int
    var sampler: ImageSampler
    var cfgRescale: Double
    var noiseSchedule: NoiseSchedule
    var skipCfgAboveSigma: Double?
    var dynamicThresholding: Bool
    var resolution: ResolutionPreset
    var qualityTagPreset: QualityTagPreset
    var transparentBackground: Bool
    var autoTextRendering: Bool
    var ucPreset: UndesiredContentPreset

    private enum CodingKeys: String, CodingKey {
        case model
        case datasetMode
        case scale
        case steps
        case sampleCount
        case sampler
        case cfgRescale
        case noiseSchedule
        case skipCfgAboveSigma
        case dynamicThresholding
        case resolution
        case qualityTagPreset
        case transparentBackground
        case autoTextRendering
        case ucPreset
    }

    init(
        model: NovelImageModel = .v45Full,
        datasetMode: PromptDatasetMode = .standard,
        scale: Double = 5.0,
        steps: Int = 28,
        sampleCount: Int = 1,
        sampler: ImageSampler = .eulerAncestral,
        cfgRescale: Double = 0.0,
        noiseSchedule: NoiseSchedule = .karras,
        skipCfgAboveSigma: Double? = nil,
        dynamicThresholding: Bool = false,
        resolution: ResolutionPreset = .normalPortrait,
        qualityTagPreset: QualityTagPreset = .standard,
        transparentBackground: Bool = false,
        autoTextRendering: Bool = true,
        ucPreset: UndesiredContentPreset = .heavy
    ) {
        self.model = model
        self.datasetMode = datasetMode.isSupported(by: model) ? datasetMode : .standard
        self.scale = min(max(scale, 1.0), 10.0)
        self.steps = min(max(steps, 1), 50)
        self.sampleCount = min(max(sampleCount, 1), 4)
        self.sampler = sampler
        self.cfgRescale = min(max(cfgRescale, 0.0), 1.0)
        self.noiseSchedule = noiseSchedule
        self.skipCfgAboveSigma = skipCfgAboveSigma
        self.dynamicThresholding = dynamicThresholding
        self.resolution = resolution
        self.qualityTagPreset = qualityTagPreset
        self.transparentBackground = transparentBackground
        self.autoTextRendering = autoTextRendering
        self.ucPreset = ucPreset
    }

    init(from params: ImageGenerationParams) {
        self.init(
            model: params.model,
            datasetMode: params.datasetMode,
            scale: params.scale,
            steps: params.steps,
            sampleCount: params.sampleCount,
            sampler: params.sampler,
            cfgRescale: params.cfgRescale,
            noiseSchedule: params.noiseSchedule,
            skipCfgAboveSigma: params.skipCfgAboveSigma,
            dynamicThresholding: params.dynamicThresholding,
            resolution: params.resolution,
            qualityTagPreset: params.qualityTagPreset,
            transparentBackground: params.transparentBackground,
            autoTextRendering: params.autoTextRendering,
            ucPreset: params.ucPreset
        )
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedModel = try container.decodeIfPresent(NovelImageModel.self, forKey: .model) ?? .v45Full
        let decodedDatasetMode =
            try container.decodeIfPresent(PromptDatasetMode.self, forKey: .datasetMode) ?? .standard
        let decodedScale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 5.0
        let decodedSteps = try container.decodeIfPresent(Int.self, forKey: .steps) ?? 28
        let decodedSampleCount = try container.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 1
        let decodedSampler = try container.decodeIfPresent(ImageSampler.self, forKey: .sampler) ?? .eulerAncestral
        let decodedCfgRescale = try container.decodeIfPresent(Double.self, forKey: .cfgRescale) ?? 0.0
        let decodedNoiseSchedule = try container.decodeIfPresent(NoiseSchedule.self, forKey: .noiseSchedule) ?? .karras
        let decodedSkipCfg = try container.decodeIfPresent(Double.self, forKey: .skipCfgAboveSigma)
        let decodedDynamicThresholding =
            try container.decodeIfPresent(Bool.self, forKey: .dynamicThresholding) ?? false
        let decodedResolution =
            try container.decodeIfPresent(ResolutionPreset.self, forKey: .resolution) ?? .normalPortrait
        let decodedQuality =
            try container.decodeIfPresent(QualityTagPreset.self, forKey: .qualityTagPreset) ?? .standard
        let decodedTransparent = try container.decodeIfPresent(Bool.self, forKey: .transparentBackground) ?? false
        let decodedAutoText = try container.decodeIfPresent(Bool.self, forKey: .autoTextRendering) ?? true
        let decodedUC =
            try container.decodeIfPresent(UndesiredContentPreset.self, forKey: .ucPreset) ?? .heavy

        self.init(
            model: decodedModel,
            datasetMode: decodedDatasetMode,
            scale: decodedScale,
            steps: decodedSteps,
            sampleCount: decodedSampleCount,
            sampler: decodedSampler,
            cfgRescale: decodedCfgRescale,
            noiseSchedule: decodedNoiseSchedule,
            skipCfgAboveSigma: decodedSkipCfg,
            dynamicThresholding: decodedDynamicThresholding,
            resolution: decodedResolution,
            qualityTagPreset: decodedQuality,
            transparentBackground: decodedTransparent,
            autoTextRendering: decodedAutoText,
            ucPreset: decodedUC
        )
    }

    /// 将快照中的生成参数写入目标 `ImageGenerationParams`，保留原有提示词、多角色、种子、导出格式与参考图不动。
    func applying(to base: ImageGenerationParams) -> ImageGenerationParams {
        var updated = base
        updated.model = model
        updated.datasetMode = datasetMode.isSupported(by: model) ? datasetMode : .standard
        updated.scale = scale
        updated.steps = steps
        updated.sampleCount = sampleCount
        updated.sampler = sampler
        updated.cfgRescale = cfgRescale
        updated.noiseSchedule = noiseSchedule
        updated.skipCfgAboveSigma = skipCfgAboveSigma
        updated.dynamicThresholding = dynamicThresholding
        updated.resolution = resolution
        updated.qualityTagPreset = qualityTagPreset
        updated.transparentBackground = transparentBackground
        updated.autoTextRendering = autoTextRendering
        updated.ucPreset = ucPreset
        return updated
    }

    /// 判断目标 `ImageGenerationParams` 当前是否与本快照完全一致。
    func matches(_ params: ImageGenerationParams) -> Bool {
        GenerationParameterSnapshot(from: params) == self
    }

    /// 供预设列表与菜单展示的紧凑参数摘要（模型 · 步数 · CFG · 像素尺寸）。
    @MainActor
    var summaryText: String {
        let modelName = NovelParameterLabels.fullModelTitle(model, datasetMode: datasetMode)
        let dims = resolution.dimensions
        let scaleText = scale.formatted(.number.precision(.fractionLength(1)))
        var parts: [String] = [modelName]
        if !model.isV5Medium {
            parts.append(String(localized: "\(steps.formatted()) 步"))
        }
        parts.append("CFG \(scaleText)")
        parts.append("\(dims.width)×\(dims.height)")
        return parts.joined(separator: " · ")
    }

    /// 平台默认注入质量词与负面词预设的紧凑摘要（供参数预设列表与菜单直接呈现）。
    @MainActor
    var platformDefaultsSummaryText: String {
        let effectiveQuality = qualityTagPreset.resolved(for: model)
        let effectiveUC: UndesiredContentPreset = model.isV5Medium ? .heavy : ucPreset
        let qualityTitle = NovelParameterLabels.qualityTagPresetTitle(effectiveQuality)
        let ucTitle = NovelParameterLabels.ucPresetTitle(effectiveUC)
        return String(localized: "质量词：\(qualityTitle) · 负面词：\(ucTitle)")
    }

    /// 供菜单副标题展示的单行摘要（含尺寸与平台默认词状态）。
    @MainActor
    var menuSubtitleText: String {
        "\(summaryText) · \(platformDefaultsSummaryText)"
    }
}
