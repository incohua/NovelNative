import Foundation

/// 严格对齐 NovelAI OpenAPI `image.ImageGenerationRequest` 的请求体模型。
public struct ImageGenerationRequest: Codable, Equatable, Sendable {
    /// 流式输出协议类型。
    public enum StreamingMode: String, Codable, Sendable {
        case msgpack
        case sse
    }

    /// 对应 OpenAPI `image.V4ConditionInput`。
    public struct V4ConditionInput: Codable, Equatable, Sendable {
        public var caption: V4ExternalCaption
        public var legacyUC: Bool?
        public var useCoords: Bool?
        public var useOrder: Bool?

        enum CodingKeys: String, CodingKey {
            case caption
            case legacyUC = "legacy_uc"
            case useCoords = "use_coords"
            case useOrder = "use_order"
        }

        public init(
            caption: V4ExternalCaption,
            legacyUC: Bool? = nil,
            useCoords: Bool? = nil,
            useOrder: Bool? = nil
        ) {
            self.caption = caption
            self.legacyUC = legacyUC
            self.useCoords = useCoords
            self.useOrder = useOrder
        }
    }

    /// 对应 OpenAPI `image.V4ExternalCaption`。
    public struct V4ExternalCaption: Codable, Equatable, Sendable {
        public var baseCaption: String
        public var charCaptions: [V4ExternalCharacterCaption]

        enum CodingKeys: String, CodingKey {
            case baseCaption = "base_caption"
            case charCaptions = "char_captions"
        }

        public init(baseCaption: String, charCaptions: [V4ExternalCharacterCaption] = []) {
            self.baseCaption = baseCaption
            self.charCaptions = charCaptions
        }
    }

    /// 对应 OpenAPI `image.V4ExternalCharacterCaption`。
    public struct V4ExternalCharacterCaption: Codable, Equatable, Sendable {
        public var charCaption: String
        public var centers: [PromptCoordinates]

        enum CodingKeys: String, CodingKey {
            case charCaption = "char_caption"
            case centers
        }

        public init(charCaption: String, centers: [PromptCoordinates]) {
            self.charCaption = charCaption
            self.centers = centers
        }
    }

    /// 对应 OpenAPI `image.Img2ImgParams`。
    public struct Img2ImgSubParams: Codable, Equatable, Sendable {
        public var strength: Double
        public var colorCorrect: Bool?
        public var noise: Double?
        public var extraNoiseSeed: UInt32?

        enum CodingKeys: String, CodingKey {
            case strength
            case colorCorrect = "color_correct"
            case noise
            case extraNoiseSeed = "extra_noise_seed"
        }

        public init(
            strength: Double,
            colorCorrect: Bool? = nil,
            noise: Double? = nil,
            extraNoiseSeed: UInt32? = nil
        ) {
            self.strength = strength
            self.colorCorrect = colorCorrect
            self.noise = noise
            self.extraNoiseSeed = extraNoiseSeed
        }
    }

    /// 对应 OpenAPI `image.UpscaleParams`（用于 V5 Max✨ Enhance 携带去模糊参数）。
    public struct UpscaleParams: Codable, Equatable, Sendable {
        public var declaredBlurSigma: Double

        enum CodingKeys: String, CodingKey {
            case declaredBlurSigma = "declared_blur_sigma"
        }

        public init(declaredBlurSigma: Double) {
            self.declaredBlurSigma = UpscaleRequest.nearestBlurSigma(to: declaredBlurSigma)
        }
    }

    /// 对应 OpenAPI `image.RequestParameters`。
    public struct Parameters: Codable, Equatable, Sendable {
        public var paramsVersion: Int
        public var width: Int
        public var height: Int
        public var scale: Double
        public var sampler: String
        public var steps: Int
        public var nSamples: Int
        public var ucPreset: Int?
        public var qualityToggle: Bool?
        public var dynamicThresholding: Bool
        public var addOriginalImage: Bool?
        public var colorCorrect: Bool?
        public var cfgRescale: Double?
        public var noiseSchedule: String
        public var seed: UInt32
        public var negativePrompt: String
        public var sm: Bool?
        public var smDyn: Bool?
        public var skipCfgAboveSigma: Double?
        public var deliberateEulerAncestralBug: Bool?
        public var preferBrownian: Bool?
        public var legacy: Bool
        public var legacyV3Extend: Bool
        public var imageFormat: String?
        public var straightAlpha: Bool?
        public var tagHintQT: Int?
        public var tagHintUCPreset: Int?
        public var tagHintTransparentBackground: Bool?
        public var upscale: UpscaleParams?
        public var upscaledEnhance: Bool?
        public var stream: StreamingMode?
        public var v4Prompt: V4ConditionInput?
        public var v4NegativePrompt: V4ConditionInput?
        public var image: String?
        public var mask: String?
        public var strength: Double?
        public var noise: Double?
        public var extraNoiseSeed: UInt32?
        public var img2img: Img2ImgSubParams?
        public var referenceImageMultiple: [String]?
        public var referenceInformationExtractedMultiple: [Double]?
        public var referenceStrengthMultiple: [Double]?
        public var normalizeReferenceStrengthMultiple: Bool?
        public var directorReferenceImages: [String]?
        public var directorReferenceDescriptions: [V4ConditionInput]?
        public var directorReferenceInformationExtracted: [Double]?
        public var directorReferenceStrengthValues: [Double]?
        public var directorReferenceSecondaryStrengthValues: [Double]?

        enum CodingKeys: String, CodingKey {
            case paramsVersion = "params_version"
            case width
            case height
            case scale
            case sampler
            case steps
            case nSamples = "n_samples"
            case ucPreset
            case qualityToggle
            case dynamicThresholding = "dynamic_thresholding"
            case addOriginalImage = "add_original_image"
            case colorCorrect = "color_correct"
            case cfgRescale = "cfg_rescale"
            case noiseSchedule = "noise_schedule"
            case seed
            case negativePrompt = "negative_prompt"
            case sm
            case smDyn = "sm_dyn"
            case skipCfgAboveSigma = "skip_cfg_above_sigma"
            case deliberateEulerAncestralBug = "deliberate_euler_ancestral_bug"
            case preferBrownian = "prefer_brownian"
            case legacy
            case legacyV3Extend = "legacy_v3_extend"
            case imageFormat = "image_format"
            case straightAlpha = "straight_alpha"
            case tagHintQT = "tag_hint_qt"
            case tagHintUCPreset = "tag_hint_uc_preset"
            case tagHintTransparentBackground = "tag_hint_transparent_background"
            case upscale
            case upscaledEnhance = "upscaled_enhance"
            case stream
            case v4Prompt = "v4_prompt"
            case v4NegativePrompt = "v4_negative_prompt"
            case image
            case mask
            case strength
            case noise
            case extraNoiseSeed = "extra_noise_seed"
            case img2img
            case referenceImageMultiple = "reference_image_multiple"
            case referenceInformationExtractedMultiple = "reference_information_extracted_multiple"
            case referenceStrengthMultiple = "reference_strength_multiple"
            case normalizeReferenceStrengthMultiple = "normalize_reference_strength_multiple"
            case directorReferenceImages = "director_reference_images"
            case directorReferenceDescriptions = "director_reference_descriptions"
            case directorReferenceInformationExtracted = "director_reference_information_extracted"
            case directorReferenceStrengthValues = "director_reference_strength_values"
            case directorReferenceSecondaryStrengthValues = "director_reference_secondary_strength_values"
        }
    }

    public var input: String
    public var model: String
    public var action: ImageGenerationAction
    public var parameters: Parameters

    public init(
        input: String,
        model: String,
        action: ImageGenerationAction,
        parameters: Parameters
    ) {
        self.input = input
        self.model = model
        self.action = action
        self.parameters = parameters
    }

    /// 统一解析当前参数实际路由的目标模型（含 V5 Full Medium 携启用精准参考时升档 V5 Full，以及局部重绘 `.inpaintingVariant` 映射）。
    ///
    /// 供 `ImageGenerationRequest`、`AnlasCalculator` 与 `PromptTokenEstimator` 三方共享，保证发包、计费与 Token 估算口径完全一致。
    public static func resolveEffectiveModel(for params: ImageGenerationParams) -> NovelImageModel {
        let action = params.resolvedAction
        let isV5BaseModel = params.model.isV5Family
        let allowsDirectorRefsForAction = action != .infill || !isV5BaseModel
        let enabledDirectorRefs = params.directorReferences.filter(\.isEnabled)
        let resolvedBaseModel: NovelImageModel =
            if params.model == .v5FullMedium, allowsDirectorRefsForAction, !enabledDirectorRefs.isEmpty {
                .v5Full
            } else {
                params.model
            }
        return action == .infill ? resolvedBaseModel.inpaintingVariant : resolvedBaseModel
    }

    /// 由高层 `ImageGenerationParams` 构建对齐官方 OpenAPI 的请求体。
    ///
    /// - Parameters:
    ///   - params: 用户的生成参数配置。
    ///   - stream: 是否启用流式传输。
    ///   - defaultSeed: 当 `params.seed` 为 nil 时使用的随机种子（测试可注入固定值）。
    public init(
        params: ImageGenerationParams,
        stream: StreamingMode? = nil,
        defaultSeed: UInt32 = ImageGenerationParams.randomSeed()
    ) {
        let action = params.resolvedAction
        let allowsDirectorRefsForAction = action != .infill || !params.model.isV5Family
        let enabledDirectorRefs = params.directorReferences.filter(\.isEnabled)
        let effectiveModel = Self.resolveEffectiveModel(for: params)
        let isV5 = effectiveModel.isV5Family
        let isV5Medium = effectiveModel.isV5Medium

        let (width, height) = params.resolution.dimensions
        let seed = params.seed.map { min($0, ImageGenerationParams.maxSeed) } ?? defaultSeed

        let effectiveSteps = isV5Medium ? 14 : params.steps
        let effectiveSampler = isV5Medium ? ImageSampler.eulerAncestral : params.sampler
        let effectiveNoise = isV5 ? NoiseSchedule.karras : params.noiseSchedule
        let effectiveUC = isV5Medium ? UndesiredContentPreset.heavy : params.ucPreset
        let resolvedQuality = params.qualityTagPreset.resolved(for: effectiveModel)

        let enabledCharacters = Array(
            params.characterPrompts
                .filter(\.isEnabled)
                .prefix(effectiveModel.maxCharacterCount)
        )
        let isTransparentBackgroundActive = effectiveModel.supportsTransparentBackground && params.transparentBackground

        let fullPrompt = Self.composeEffectivePositivePrompt(
            for: params,
            effectiveModel: effectiveModel,
            enabledCharacters: enabledCharacters
        )
        let fullNegative = Self.composeEffectiveNegativePrompt(
            for: params,
            effectiveModel: effectiveModel
        )

        let useCoords = !params.autoCharacterPositions && !enabledCharacters.isEmpty
        let v4Prompt = V4ConditionInput(
            caption: V4ExternalCaption(
                baseCaption: fullPrompt,
                charCaptions: enabledCharacters.map {
                    V4ExternalCharacterCaption(
                        charCaption: PromptTagParser.strippingDisabledTags(from: $0.prompt),
                        centers: [$0.center]
                    )
                }
            ),
            legacyUC: false,
            useCoords: useCoords,
            useOrder: true
        )
        let v4Negative = V4ConditionInput(
            caption: V4ExternalCaption(
                baseCaption: fullNegative,
                charCaptions: enabledCharacters.map {
                    V4ExternalCharacterCaption(
                        charCaption: isV5Medium ? "" : PromptTagParser.strippingDisabledTags(from: $0.negativePrompt),
                        centers: [$0.center]
                    )
                }
            ),
            legacyUC: false,
            useCoords: useCoords,
            useOrder: true
        )

        let sourceBase64 = params.img2img?.sourceImageData.base64EncodedString()
        let maskBase64 = params.img2img?.maskData?.base64EncodedString()
        let isEulerAncestral = effectiveSampler == .eulerAncestral

        let img2imgSub: Img2ImgSubParams?
        if let imgParams = params.img2img, action == .infill, imgParams.strength < 1.0 {
            img2imgSub = Img2ImgSubParams(strength: imgParams.strength, colorCorrect: imgParams.colorCorrect)
        } else {
            img2imgSub = nil
        }

        let isMaxEnhanceActive: Bool =
            if let imgParams = params.img2img,
                imgParams.upscaledEnhance,
                action == .img2img,
                MaxEnhanceGeometry.canApplyMaxEnhance(
                    model: effectiveModel,
                    inputWidth: width,
                    inputHeight: height,
                    isInfill: false
                )
            {
                true
            } else {
                false
            }
        let upscaleParams: UpscaleParams? =
            if isMaxEnhanceActive, let blurSigma = params.img2img?.upscaleBlurSigma {
                UpscaleParams(declaredBlurSigma: blurSigma)
            } else {
                nil
            }

        // 精准参考能力矩阵：V4.5 支持全模式（含局部重绘）；V5 通常模式支持文生图与图生图（不含局部重绘）；
        // 精准参考与 Vibe Transfer 互斥，最多携带 16 张有效且兼容当前模型的参考图。
        let activeDirectorRefs: [(reference: DirectorReference, resolvedKind: DirectorReference.Kind)] =
            if allowsDirectorRefsForAction && !isV5Medium {
                enabledDirectorRefs.compactMap { ref in
                    guard let resolvedKind = ref.kind.resolved(for: effectiveModel) else { return nil }
                    return (ref, resolvedKind)
                }
                .prefix(DirectorReference.maxCount)
                .map { $0 }
            } else {
                []
            }
        let useDirectorRefs = !activeDirectorRefs.isEmpty
        let activeVibes = Array(params.vibeReferences.prefix(VibeReference.maxCount))
        let useVibes = !isV5 && !useDirectorRefs && !activeVibes.isEmpty

        let wireFormat: String?
        switch params.outputFormat {
        case .png: wireFormat = "png"
        case .webp: wireFormat = "webp"
        case .jpeg: wireFormat = nil
        }

        self.input = fullPrompt
        self.model = effectiveModel.rawIdentifier
        self.action = action
        self.parameters = Parameters(
            paramsVersion: isV5 ? 4 : 3,
            width: width,
            height: height,
            scale: params.scale,
            sampler: effectiveSampler.rawValue,
            steps: effectiveSteps,
            nSamples: params.sampleCount,
            ucPreset: effectiveUC.wirePresetIndex(for: effectiveModel),
            qualityToggle: isV5 ? nil : resolvedQuality.isEnabled,
            dynamicThresholding: isV5 ? false : params.dynamicThresholding,
            addOriginalImage: action == .infill ? true : nil,
            colorCorrect: action == .img2img ? params.img2img?.colorCorrect : nil,
            cfgRescale: isV5Medium ? nil : params.cfgRescale,
            noiseSchedule: effectiveNoise.rawValue,
            seed: seed,
            negativePrompt: fullNegative,
            sm: nil,
            smDyn: nil,
            skipCfgAboveSigma: isV5 ? nil : params.skipCfgAboveSigma,
            deliberateEulerAncestralBug: isEulerAncestral ? false : nil,
            preferBrownian: isEulerAncestral ? true : nil,
            legacy: false,
            legacyV3Extend: false,
            imageFormat: wireFormat,
            straightAlpha: isV5 ? true : nil,
            tagHintQT: resolvedQuality.wireTagHint,
            tagHintUCPreset: effectiveUC.tagHintUCPreset,
            tagHintTransparentBackground: isTransparentBackgroundActive ? true : nil,
            upscale: upscaleParams,
            upscaledEnhance: isMaxEnhanceActive ? true : nil,
            stream: stream,
            v4Prompt: v4Prompt,
            v4NegativePrompt: v4Negative,
            image: sourceBase64,
            mask: maskBase64,
            strength: params.img2img?.strength,
            noise: params.img2img?.noise,
            extraNoiseSeed: params.img2img.map { $0.extraNoiseSeed ?? seed },
            img2img: img2imgSub,
            referenceImageMultiple: useVibes
                ? activeVibes.map { $0.encodedData.base64EncodedString() }
                : nil,
            referenceInformationExtractedMultiple: useVibes
                ? activeVibes.map(\.informationExtracted)
                : nil,
            referenceStrengthMultiple: useVibes
                ? activeVibes.map(\.strength)
                : nil,
            normalizeReferenceStrengthMultiple: (useVibes && params.normalizeVibeStrength) ? true : nil,
            directorReferenceImages: useDirectorRefs
                ? activeDirectorRefs.map { $0.reference.imageData.base64EncodedString() }
                : nil,
            directorReferenceDescriptions: useDirectorRefs
                ? activeDirectorRefs.map { item in
                    V4ConditionInput(
                        caption: V4ExternalCaption(baseCaption: item.resolvedKind.rawValue),
                        legacyUC: false
                    )
                }
                : nil,
            directorReferenceInformationExtracted: useDirectorRefs
                ? activeDirectorRefs.map(\.reference.informationExtracted)
                : nil,
            directorReferenceStrengthValues: useDirectorRefs
                ? activeDirectorRefs.map(\.reference.strength)
                : nil,
            directorReferenceSecondaryStrengthValues: useDirectorRefs
                ? activeDirectorRefs.map { item in
                    // V5 取消 Fidelity，线上传参固定为 0.0；V4.5 线上传参为 1.0 - fidelity
                    isV5 ? 0.0 : Self.wireSecondaryStrength(forFidelity: item.reference.fidelity)
                }
                : nil
        )
    }

    /// 官方 V4.5 Precise Reference 线上传参 `director_reference_secondary_strength_values = 1.0 - fidelity`。
    public static func wireSecondaryStrength(forFidelity fidelity: Double) -> Double {
        let clamped = min(max(fidelity, 0.0), 1.0)
        let inverted = ((1.0 - clamped) * 10_000.0).rounded() / 10_000.0
        return inverted == 0.0 ? 0.0 : inverted
    }

    /// 组装实际发送给服务端的完整正向提示词（供请求编码与实时 Token 计量共享唯一口径）。
    public static func composeEffectivePositivePrompt(
        for params: ImageGenerationParams,
        effectiveModel: NovelImageModel,
        enabledCharacters: [CharacterPrompt]
    ) -> String {
        let resolvedQuality = params.qualityTagPreset.resolved(for: effectiveModel)
        let rawBase = params.basePrompt(for: effectiveModel)
        let stripped = PromptTagParser.strippingDisabledTags(from: rawBase)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 若用户手写显式 `Text:` 块，先把正文与 `Text:` 尾块拆分，避免透明背景或质量词插到 `Text:` 后面被误渲染成画面文字。
        let (bodyWithoutText, explicitTextBlock) = V5TextRenderingPreprocessor.splitExplicitTextRendering(in: stripped)
        var assembled = bodyWithoutText

        if effectiveModel.supportsTransparentBackground,
            params.transparentBackground,
            !V5TextRenderingPreprocessor.containsTransparentBackgroundTag(in: assembled)
        {
            assembled = appendTag("transparent background", to: assembled)
        }

        if let quality = UndesiredContentPreset.qualityTags(for: effectiveModel, preset: resolvedQuality) {
            assembled = appendTag(quality, to: assembled)
        }

        if let explicitTextBlock {
            return V5TextRenderingPreprocessor.appendingTextBlock(explicitTextBlock, to: assembled)
        }

        if effectiveModel.supportsAutoTextRendering, params.autoTextRendering {
            return V5TextRenderingPreprocessor.appendAutoTextBlockIfNeeded(
                to: assembled,
                rawBasePrompt: rawBase,
                characterPrompts: enabledCharacters.map(\.prompt)
            )
        }
        return assembled
    }

    /// 组装实际发送给服务端的完整负向提示词（供请求编码与实时 Token 计量共享唯一口径）。
    public static func composeEffectiveNegativePrompt(
        for params: ImageGenerationParams,
        effectiveModel: NovelImageModel
    ) -> String {
        let isV5Medium = effectiveModel.isV5Medium
        let effectiveUC = isV5Medium ? UndesiredContentPreset.heavy : params.ucPreset
        return composeNegativePrompt(
            base: isV5Medium ? "" : params.negativePrompt,
            preset: effectiveUC,
            model: effectiveModel
        )
    }

    private static func appendTag(_ tag: String, to base: String) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return tag }
        if trimmed.hasSuffix(",") {
            return "\(trimmed) \(tag)"
        }
        return "\(trimmed), \(tag)"
    }

    private static func composeNegativePrompt(
        base: String,
        preset: UndesiredContentPreset,
        model: NovelImageModel
    ) -> String {
        let stripped = PromptTagParser.strippingDisabledTags(from: base)
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prefix = preset.promptPrefix(for: model) else {
            return trimmed
        }
        return trimmed.isEmpty ? prefix : "\(prefix), \(trimmed)"
    }
}
