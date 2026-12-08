import Foundation

/// 解析或序列化 `.naiv4vibe` / `.naiv4vibebundle` 与 PNG 配方分享卡时的强类型错误。
public enum VibeTransferError: Error, Equatable, Sendable {
    case emptyData
    case payloadTooLarge
    case invalidJSON
    case unsupportedIdentifier(String)
    case unsupportedVersion(Int)
    case invalidBase64Encoding
    case emptyBundle
    case invalidPNGData
    case recipeChunkNotFound
}
