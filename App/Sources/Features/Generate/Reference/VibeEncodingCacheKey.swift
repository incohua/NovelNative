import CryptoKit
import Foundation
import NovelCore

/// Vibe 编码结果缓存键：同一张源图在同一模型、提取度、遮罩与编码参数下无需重复调用 `/ai/encode-vibe`。
nonisolated struct VibeEncodingCacheKey: Hashable, Sendable {
    let imageDigestBytes: [UInt8]
    let modelIdentifier: String
    let quantizedInformationExtracted: Int
    let maskDigestBytes: [UInt8]?
    let cropToMask: Bool
    let focusSeed: Int?
    let infoExtractSeed: Int?

    init(
        imageData: Data,
        model: NovelImageModel,
        informationExtracted: Double,
        maskData: Data? = nil,
        cropToMask: Bool = false,
        focusSeed: Int? = nil,
        infoExtractSeed: Int? = nil
    ) {
        let maskDigest: [UInt8]? =
            if let maskData, !maskData.isEmpty {
                Array(SHA256.hash(data: maskData))
            } else {
                nil
            }
        self.imageDigestBytes = Array(SHA256.hash(data: imageData))
        self.modelIdentifier = model.rawIdentifier
        self.quantizedInformationExtracted = Int((min(max(informationExtracted, 0.0), 1.0) * 100).rounded())
        self.maskDigestBytes = maskDigest
        self.cropToMask = maskDigest != nil ? cropToMask : false
        self.focusSeed = focusSeed
        self.infoExtractSeed = infoExtractSeed
    }

    init(
        imageDigestBytes: [UInt8],
        model: NovelImageModel,
        informationExtracted: Double,
        maskDigestBytes: [UInt8]? = nil,
        cropToMask: Bool = false,
        focusSeed: Int? = nil,
        infoExtractSeed: Int? = nil
    ) {
        self.imageDigestBytes = imageDigestBytes
        self.modelIdentifier = model.rawIdentifier
        self.quantizedInformationExtracted = Int((min(max(informationExtracted, 0.0), 1.0) * 100).rounded())
        self.maskDigestBytes = maskDigestBytes
        self.cropToMask = maskDigestBytes != nil ? cropToMask : false
        self.focusSeed = focusSeed
        self.infoExtractSeed = infoExtractSeed
    }
}
