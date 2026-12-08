import Foundation

/// Vibe Transfer 参考项：既可传入已编码的 Vibe 数据，也可直接传编码后的 Base64 字符串。
public struct VibeReference: Codable, Equatable, Hashable, Sendable {
    /// 官方 Multivibe 单次请求最大数量上限。
    public static let maxCount = 16
    /// 不触发超额推理加费的免费 Vibe 数量上限（第 5 张起每张额外计费）。
    public static let freeReferenceCount = 4

    /// 经 `/ai/encode-vibe` 编码后得到的二进制数据（或兼容服务直接接受的图片字节）。
    public var encodedData: Data
    /// 参考强度（0.0...1.0，默认 0.6）。
    public var strength: Double
    /// 信息提取度（0.0...1.0，默认 1.0）。
    public var informationExtracted: Double

    public init(
        encodedData: Data,
        strength: Double = 0.6,
        informationExtracted: Double = 1.0
    ) {
        self.encodedData = encodedData
        self.strength = min(max(strength, 0.0), 1.0)
        self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
    }
}
