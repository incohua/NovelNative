import Foundation

/// 面向 App 层的强类型图像生成参数，屏蔽 V4.5 / V5 的协议组装细节。
public struct ImageGenerationParams: Codable, Equatable, Sendable {
    public var model: NovelImageModel
    /// 数据集模式（`.standard` 无前缀、`.furry` 拼接 `fur dataset, `、`.background` 拼接 `background dataset, `，不改动用户提示词原文）。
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
    /// V5 原生透明背景生成开关（开启时在请求层自动追加 `transparent background` 与 `tag_hint_transparent_background: true`）。
    public var transparentBackground: Bool
    /// V5 引号文本渲染自动预处理开关（开启时从基础与角色提示词提取引号内文字并在请求末尾自动拼接官方 `Text:` 块，默认开启）。
    public var autoTextRendering: Bool
    public var prompt: String
    public var negativePrompt: String
    /// 质量增强词档位（V5 支持关闭 / 标准 / 轻量；V4.5 将轻量自动归一为标准）。
    public var qualityTagPreset: QualityTagPreset
    /// 向后兼容的质量增强词布尔开关（写 `true` 时若当前关闭则切至 `.standard`）。
    public var qualityToggle: Bool {
        get { qualityTagPreset.isEnabled }
        set {
            if newValue {
                if qualityTagPreset == .off {
                    qualityTagPreset = .standard
                }
            } else {
                qualityTagPreset = .off
            }
        }
    }
    public var ucPreset: UndesiredContentPreset
    public var resolution: ResolutionPreset
    public var steps: Int
    public var scale: Double
    public var cfgRescale: Double
    public var sampler: ImageSampler
    public var noiseSchedule: NoiseSchedule
    /// 随机种子；为 `nil` 时由请求组装器生成随机种子。
    public var seed: UInt32?
    public var sampleCount: Int
    public var outputFormat: ImageOutputFormat
    /// 历史 V3 元数据兼容字段（V4.5 / V5 请求不发送）。
    public var smea: Bool
    /// 历史 V3 元数据兼容字段（V4.5 / V5 请求不发送）。
    public var smeaDyn: Bool
    /// Dynamic Thresholding（Decrisper，仅非 V5 模型支持）。
    public var dynamicThresholding: Bool
    /// Variety+ 阈值（非 V5 模型支持；常规开启值为 `19.0` 或 `58.0`）。
    public var skipCfgAboveSigma: Double?
    /// V4 / V4.5 / V5 多角色提示词。
    public var characterPrompts: [CharacterPrompt]
    /// 多角色是否由模型自动决定站位（对应 V4 `use_coords == false`）。
    public var autoCharacterPositions: Bool
    /// 图生图 / 局部重绘参数；为 `nil` 时执行文生图。
    public var img2img: Img2ImgParameters?
    /// Vibe Transfer 参考列表（最多 16 张；若同时设置 `directorReferences`，优先生效后者）。
    public var vibeReferences: [VibeReference]
    /// 多 Vibe 参考强度自动归一化开关（对应 OpenAPI `normalize_reference_strength_multiple`，仅携带 Vibe 时发送）。
    public var normalizeVibeStrength: Bool
    /// 角色 / 精准参考图列表（与 `vibeReferences` 互斥）。
    public var directorReferences: [DirectorReference]

    /// 官方 OpenAPI 支持的最大随机种子（`2^32 - 9`，预留批量递增余量避免 `UInt32` 溢出）。
    public static let maxSeed: UInt32 = 4_294_967_287

    /// 生成位于官方合法区间 `1...maxSeed` 内的随机种子。
    public static func randomSeed() -> UInt32 {
        UInt32.random(in: 1...maxSeed)
    }

    /// 解析用户输入的种子文本（提取 ASCII 数字，自动忽略空白与分隔符，超上限钳制为 `maxSeed`）；无有效数字时返回 `nil`。
    public static func parseSeed(_ text: String) -> UInt32? {
        let digits = text.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }
        guard !digits.isEmpty else { return nil }
        let trimmedDigits = String(digits.drop { $0 == "0" })
        if trimmedDigits.isEmpty {
            return 0
        }
        if trimmedDigits.count > 10 {
            return maxSeed
        }
        guard let raw = UInt64(trimmedDigits) else { return maxSeed }
        return UInt32(min(raw, UInt64(maxSeed)))
    }

    /// 在 `0...maxSeed` 合法区间内按有符号步长安全偏移种子（支持正负递增递减环绕）。
    public static func stepSeed(_ base: UInt32, by delta: Int) -> UInt32 {
        let span = Int64(maxSeed) + 1
        let clampedBase = Int64(min(base, maxSeed))
        let shifted = (clampedBase + Int64(delta)) % span
        return UInt32(shifted >= 0 ? shifted : shifted + span)
    }

    /// 在 `0...maxSeed` 合法区间内按样本序号安全递增种子，避免接近上限时越界。
    public static func offsetSeed(_ base: UInt32, by sampleOffset: Int) -> UInt32 {
        stepSeed(base, by: max(0, sampleOffset))
    }

    /// 自动根据是否提供源图与蒙版推导请求动作。
    public var resolvedAction: ImageGenerationAction {
        guard let img2img else { return .generate }
        return img2img.maskData == nil ? .img2img : .infill
    }

    /// 去除首尾空白并按当前数据集模式拼接 `fur dataset, ` 或 `background dataset, ` 前缀后的基础提示词（若用户已手动填写则不重复拼接）。
    ///
    /// - Parameter effectiveModel: 实际请求使用的模型（局部重绘时为 inpainting 变体）；不支持对应模式的模型不拼前缀。
    public func basePrompt(for effectiveModel: NovelImageModel) -> String {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard datasetMode.isSupported(by: effectiveModel), let prefix = datasetMode.promptPrefix else {
            return trimmed
        }
        if datasetMode.matchesLeadingTag(in: trimmed) {
            return trimmed
        }
        return trimmed.isEmpty ? prefix : "\(prefix) \(trimmed)"
    }

    public init(
        model: NovelImageModel = .v45Full,
        furryMode: Bool = false,
        datasetMode: PromptDatasetMode? = nil,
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
        sampleCount: Int = 1,
        outputFormat: ImageOutputFormat = .png,
        smea: Bool = false,
        smeaDyn: Bool = false,
        dynamicThresholding: Bool = false,
        skipCfgAboveSigma: Double? = nil,
        characterPrompts: [CharacterPrompt] = [],
        autoCharacterPositions: Bool = false,
        img2img: Img2ImgParameters? = nil,
        vibeReferences: [VibeReference] = [],
        normalizeVibeStrength: Bool = false,
        directorReferences: [DirectorReference] = [],
        transparentBackground: Bool = false,
        autoTextRendering: Bool = true
    ) {
        self.model = model
        self.datasetMode = datasetMode ?? (furryMode ? .furry : .standard)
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
        self.sampleCount = max(1, sampleCount)
        self.outputFormat = outputFormat
        self.smea = smea
        self.smeaDyn = smeaDyn
        self.dynamicThresholding = dynamicThresholding
        self.skipCfgAboveSigma = skipCfgAboveSigma
        self.characterPrompts = characterPrompts
        self.autoCharacterPositions = autoCharacterPositions
        self.img2img = img2img
        self.vibeReferences = vibeReferences
        self.normalizeVibeStrength = normalizeVibeStrength
        self.directorReferences = directorReferences
        self.transparentBackground = transparentBackground
        self.autoTextRendering = autoTextRendering
    }

    private enum CodingKeys: String, CodingKey {
        case model
        case datasetMode
        case furryMode
        case prompt
        case negativePrompt
        case qualityToggle
        case qualityTagPreset
        case ucPreset
        case resolution
        case steps
        case scale
        case cfgRescale
        case sampler
        case noiseSchedule
        case seed
        case sampleCount
        case outputFormat
        case smea
        case smeaDyn
        case dynamicThresholding
        case skipCfgAboveSigma
        case characterPrompts
        case autoCharacterPositions
        case img2img
        case vibeReferences
        case normalizeVibeStrength
        case directorReferences
        case transparentBackground
        case autoTextRendering
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decode(NovelImageModel.self, forKey: .model)
        if let decodedMode = try container.decodeIfPresent(PromptDatasetMode.self, forKey: .datasetMode) {
            datasetMode = decodedMode
        } else {
            let legacyFurry = try container.decodeIfPresent(Bool.self, forKey: .furryMode) ?? false
            datasetMode = legacyFurry ? .furry : .standard
        }
        prompt = try container.decode(String.self, forKey: .prompt)
        negativePrompt = try container.decodeIfPresent(String.self, forKey: .negativePrompt) ?? ""
        if let decodedPreset = try container.decodeIfPresent(QualityTagPreset.self, forKey: .qualityTagPreset) {
            qualityTagPreset = decodedPreset
        } else {
            let legacyToggle = try container.decodeIfPresent(Bool.self, forKey: .qualityToggle) ?? true
            qualityTagPreset = legacyToggle ? .standard : .off
        }
        ucPreset = try container.decodeIfPresent(UndesiredContentPreset.self, forKey: .ucPreset) ?? .heavy
        resolution = try container.decodeIfPresent(ResolutionPreset.self, forKey: .resolution) ?? .normalPortrait
        steps = max(1, try container.decodeIfPresent(Int.self, forKey: .steps) ?? 28)
        scale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 5.0
        cfgRescale = try container.decodeIfPresent(Double.self, forKey: .cfgRescale) ?? 0.0
        sampler = try container.decodeIfPresent(ImageSampler.self, forKey: .sampler) ?? .eulerAncestral
        noiseSchedule = try container.decodeIfPresent(NoiseSchedule.self, forKey: .noiseSchedule) ?? .karras
        seed = try container.decodeIfPresent(UInt32.self, forKey: .seed)
        sampleCount = max(1, try container.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 1)
        outputFormat = try container.decodeIfPresent(ImageOutputFormat.self, forKey: .outputFormat) ?? .png
        smea = try container.decodeIfPresent(Bool.self, forKey: .smea) ?? false
        smeaDyn = try container.decodeIfPresent(Bool.self, forKey: .smeaDyn) ?? false
        dynamicThresholding = try container.decodeIfPresent(Bool.self, forKey: .dynamicThresholding) ?? false
        skipCfgAboveSigma = try container.decodeIfPresent(Double.self, forKey: .skipCfgAboveSigma)
        characterPrompts = try container.decodeIfPresent([CharacterPrompt].self, forKey: .characterPrompts) ?? []
        autoCharacterPositions = try container.decodeIfPresent(Bool.self, forKey: .autoCharacterPositions) ?? false
        img2img = try container.decodeIfPresent(Img2ImgParameters.self, forKey: .img2img)
        vibeReferences = try container.decodeIfPresent([VibeReference].self, forKey: .vibeReferences) ?? []
        normalizeVibeStrength = try container.decodeIfPresent(Bool.self, forKey: .normalizeVibeStrength) ?? false
        directorReferences = try container.decodeIfPresent([DirectorReference].self, forKey: .directorReferences) ?? []
        transparentBackground = try container.decodeIfPresent(Bool.self, forKey: .transparentBackground) ?? false
        autoTextRendering = try container.decodeIfPresent(Bool.self, forKey: .autoTextRendering) ?? true
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        try container.encode(datasetMode, forKey: .datasetMode)
        try container.encode(furryMode, forKey: .furryMode)
        try container.encode(prompt, forKey: .prompt)
        try container.encode(negativePrompt, forKey: .negativePrompt)
        try container.encode(qualityToggle, forKey: .qualityToggle)
        try container.encode(qualityTagPreset, forKey: .qualityTagPreset)
        try container.encode(ucPreset, forKey: .ucPreset)
        try container.encode(resolution, forKey: .resolution)
        try container.encode(steps, forKey: .steps)
        try container.encode(scale, forKey: .scale)
        try container.encode(cfgRescale, forKey: .cfgRescale)
        try container.encode(sampler, forKey: .sampler)
        try container.encode(noiseSchedule, forKey: .noiseSchedule)
        try container.encodeIfPresent(seed, forKey: .seed)
        try container.encode(sampleCount, forKey: .sampleCount)
        try container.encode(outputFormat, forKey: .outputFormat)
        try container.encode(smea, forKey: .smea)
        try container.encode(smeaDyn, forKey: .smeaDyn)
        try container.encode(dynamicThresholding, forKey: .dynamicThresholding)
        try container.encodeIfPresent(skipCfgAboveSigma, forKey: .skipCfgAboveSigma)
        try container.encode(characterPrompts, forKey: .characterPrompts)
        try container.encode(autoCharacterPositions, forKey: .autoCharacterPositions)
        try container.encodeIfPresent(img2img, forKey: .img2img)
        try container.encode(vibeReferences, forKey: .vibeReferences)
        try container.encode(normalizeVibeStrength, forKey: .normalizeVibeStrength)
        try container.encode(directorReferences, forKey: .directorReferences)
        try container.encode(transparentBackground, forKey: .transparentBackground)
        try container.encode(autoTextRendering, forKey: .autoTextRendering)
    }
}
