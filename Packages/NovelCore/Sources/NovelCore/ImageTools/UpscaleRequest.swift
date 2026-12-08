import Foundation

/// 对应 OpenAPI `image.UpscaleRequest`（`/ai/upscale`）。
public struct UpscaleRequest: Codable, Equatable, Sendable {
    /// 官方 OpenAPI 规定的 `declared_blur_sigma` 合法离散档位。
    public static let blurSigmaPresets: [Double] = [0.0, 0.30, 0.35, 0.40, 0.45, 0.50]

    /// 官方独立超分支持的最大输入总像素（3,145,728）。
    public static let maxInputPixels = 3_145_728

    public var image: String
    public var model: NovelImageModel
    public var declaredBlurSigma: Double?

    enum CodingKeys: String, CodingKey {
        case image
        case model
        case declaredBlurSigma = "declared_blur_sigma"
    }

    /// 将任意模糊系数就近取整到官方合法档位 `[0.0, 0.30, 0.35, 0.40, 0.45, 0.50]`。
    public static func nearestBlurSigma(to value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return blurSigmaPresets.min(by: { abs($0 - value) < abs($1 - value) }) ?? 0.0
    }

    public init(
        imageData: Data,
        model: NovelImageModel = .v5Full,
        declaredBlurSigma: Double? = nil
    ) {
        self.image = imageData.base64EncodedString()
        self.model = model.upscaleVariant
        self.declaredBlurSigma = declaredBlurSigma.map(Self.nearestBlurSigma(to:))
    }
}
