import Foundation

/// 写入 PNG 配方分享卡 `iTXt` 块（关键字 `"NovelNativeRecipe"`）的完整配方载荷。
public struct RecipeCardPayload: Codable, Equatable, Hashable, Sendable {
    public static let expectedIdentifier = "novel-native-recipe-card"
    public static let supportedVersion = 1
    public static let pngKeyword = "NovelNativeRecipe"

    public var identifier: String
    public var version: Int
    public var name: String
    public var positivePrompt: String
    public var negativePrompt: String
    /// 独立保存的无外框轻量封面图 Base64，避免导入后再分享产生画框套娃。
    public var coverImageBase64: String?
    public var vibes: [RecipeCardVibeEntry]
    public var createdAt: Int64?

    public init(
        identifier: String = RecipeCardPayload.expectedIdentifier,
        version: Int = RecipeCardPayload.supportedVersion,
        name: String,
        positivePrompt: String = "",
        negativePrompt: String = "",
        coverImageBase64: String? = nil,
        vibes: [RecipeCardVibeEntry] = [],
        createdAt: Int64? = nil
    ) {
        self.identifier = identifier
        self.version = version
        self.name = name
        self.positivePrompt = positivePrompt
        self.negativePrompt = negativePrompt
        self.coverImageBase64 = coverImageBase64
        self.vibes = vibes
        self.createdAt = createdAt ?? Int64(Date.now.timeIntervalSince1970 * 1_000)
    }

    public func validate() throws(VibeTransferError) {
        guard identifier == Self.expectedIdentifier else {
            throw .unsupportedIdentifier(identifier)
        }
        guard version == Self.supportedVersion else {
            throw .unsupportedVersion(version)
        }
        if let coverImageBase64, !coverImageBase64.isEmpty {
            guard VibeTransferFile.decodeBase64Payload(coverImageBase64) != nil else {
                throw .invalidBase64Encoding
            }
        }
        for entry in vibes {
            if let vibeFile = entry.vibeFile {
                try vibeFile.validate()
            }
        }
    }

    /// 解码无外框封面图字节（支持纯 Base64 与 Data URL）。
    public func decodedCoverImageData() -> Data? {
        guard let coverImageBase64, !coverImageBase64.isEmpty else { return nil }
        return VibeTransferFile.decodeBase64Payload(coverImageBase64)
    }
}
