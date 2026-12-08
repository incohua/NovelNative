import Foundation

/// 对应 OpenAPI `image.EncodeVibeRequest`（`/ai/encode-vibe`）。
public struct EncodeVibeRequest: Codable, Equatable, Sendable {
    public var image: String
    public var model: NovelImageModel
    public var informationExtracted: Double
    public var mask: String?
    public var cropToMask: Bool?
    public var focusSeed: Int?
    public var infoExtractSeed: Int?

    enum CodingKeys: String, CodingKey {
        case image
        case model
        case informationExtracted = "information_extracted"
        case mask
        case cropToMask = "crop_to_mask"
        case focusSeed = "focus_seed"
        case infoExtractSeed = "info_extract_seed"
    }

    public init(
        imageData: Data,
        model: NovelImageModel = .v45Full,
        informationExtracted: Double = 1.0,
        maskData: Data? = nil,
        cropToMask: Bool? = nil,
        focusSeed: Int? = nil,
        infoExtractSeed: Int? = nil
    ) {
        self.image = imageData.base64EncodedString()
        self.model = model
        self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
        self.mask = maskData?.base64EncodedString()
        self.cropToMask = cropToMask
        self.focusSeed = focusSeed
        self.infoExtractSeed = infoExtractSeed
    }
}
