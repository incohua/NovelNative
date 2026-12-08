import Foundation

/// 图生图（img2img）与局部重绘（infill）的附加参数。
public struct Img2ImgParameters: Codable, Equatable, Hashable, Sendable {
    /// 源图原始字节（PNG / JPEG / WebP）。
    public var sourceImageData: Data
    /// 局部重绘蒙版字节（仅 `inpaint` 模式需要，白色区域重绘、黑色区域保留）。
    public var maskData: Data?
    /// 重绘强度（0.0...1.0，默认 0.7）。
    public var strength: Double
    /// 附加噪声（0.0...1.0，默认 0.0）。
    public var noise: Double
    /// 额外的随机种子（不传则复用主种子）。
    public var extraNoiseSeed: UInt32?
    /// 是否自动开启色彩校正（V4.5/V5 且 strength < 1 时启用）。
    public var colorCorrect: Bool
    /// 是否启用 V5 Max✨ Enhance（仅 V5 `img2img` 且无蒙版时生效，对应 `parameters.upscaled_enhance`）。
    public var upscaledEnhance: Bool
    /// Max✨ Enhance 伴随的去模糊系数（对应 `parameters.upscale.declared_blur_sigma`，自动吸附至官方离散档位）。
    public var upscaleBlurSigma: Double?

    enum CodingKeys: String, CodingKey {
        case sourceImageData
        case maskData
        case strength
        case noise
        case extraNoiseSeed
        case colorCorrect
        case upscaledEnhance
        case upscaleBlurSigma
    }

    public init(
        sourceImageData: Data,
        maskData: Data? = nil,
        strength: Double = 0.7,
        noise: Double = 0.0,
        extraNoiseSeed: UInt32? = nil,
        colorCorrect: Bool = true,
        upscaledEnhance: Bool = false,
        upscaleBlurSigma: Double? = nil
    ) {
        self.sourceImageData = sourceImageData
        self.maskData = maskData
        self.strength = min(max(strength, 0.0), 1.0)
        self.noise = min(max(noise, 0.0), 1.0)
        self.extraNoiseSeed = extraNoiseSeed
        self.colorCorrect = colorCorrect
        self.upscaledEnhance = upscaledEnhance
        self.upscaleBlurSigma = upscaleBlurSigma.map(UpscaleRequest.nearestBlurSigma(to:))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let source = try container.decode(Data.self, forKey: .sourceImageData)
        let mask = try container.decodeIfPresent(Data.self, forKey: .maskData)
        let strength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 0.7
        let noise = try container.decodeIfPresent(Double.self, forKey: .noise) ?? 0.0
        let extraNoiseSeed = try container.decodeIfPresent(UInt32.self, forKey: .extraNoiseSeed)
        let colorCorrect = try container.decodeIfPresent(Bool.self, forKey: .colorCorrect) ?? true
        let upscaledEnhance = try container.decodeIfPresent(Bool.self, forKey: .upscaledEnhance) ?? false
        let upscaleBlurSigma = try container.decodeIfPresent(Double.self, forKey: .upscaleBlurSigma)
        self.init(
            sourceImageData: source,
            maskData: mask,
            strength: strength,
            noise: noise,
            extraNoiseSeed: extraNoiseSeed,
            colorCorrect: colorCorrect,
            upscaledEnhance: upscaledEnhance,
            upscaleBlurSigma: upscaleBlurSigma
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sourceImageData, forKey: .sourceImageData)
        try container.encodeIfPresent(maskData, forKey: .maskData)
        try container.encode(strength, forKey: .strength)
        try container.encode(noise, forKey: .noise)
        try container.encodeIfPresent(extraNoiseSeed, forKey: .extraNoiseSeed)
        try container.encode(colorCorrect, forKey: .colorCorrect)
        try container.encode(upscaledEnhance, forKey: .upscaledEnhance)
        try container.encodeIfPresent(upscaleBlurSigma, forKey: .upscaleBlurSigma)
    }
}
