import Foundation

/// 原图生成元数据解析错误。
public enum NovelImageMetadataError: Error, Equatable, Sendable {
    case emptyImageData
    case invalidImageFormat
    case metadataNotFound
    case malformedMetadata
}
