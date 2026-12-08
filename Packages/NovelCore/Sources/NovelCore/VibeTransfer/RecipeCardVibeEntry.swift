import Foundation

/// PNG 配方分享卡内单条 Vibe 风格参考的配置与预编码/源图载荷。
public struct RecipeCardVibeEntry: Codable, Equatable, Hashable, Sendable {
    public var strength: Double
    public var informationExtracted: Double
    public var vibeFile: VibeTransferFile?

    public init(
        strength: Double = 0.6,
        informationExtracted: Double = 1.0,
        vibeFile: VibeTransferFile? = nil
    ) {
        self.strength = min(max(strength, 0.0), 1.0)
        self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
        self.vibeFile = vibeFile
    }
}
