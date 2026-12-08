import Foundation

/// 原图内嵌生成元数据的提取通道来源。
public enum NovelImageMetadataSource: String, Codable, Equatable, Sendable {
    /// PNG 文本块（`tEXt` / `zTXt` / `iTXt`）。
    case pngTextChunk
    /// WebP / TIFF / JPEG 的 EXIF 元数据。
    case exif
    /// NovelAI 专有 Alpha 通道最低有效位隐写（`stealth_pngcomp` / `stealth_pnginfo`）。
    case stealthAlpha
}
