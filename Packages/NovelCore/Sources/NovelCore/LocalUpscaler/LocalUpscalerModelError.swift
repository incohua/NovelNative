import Foundation

/// 按需下载、校验与解包本地超分模型过程中的强类型错误。
public enum LocalUpscalerModelError: Error, Equatable, Sendable {
    case networkFailed
    case downloadInterrupted
    case httpFailed(Int)
    case checksumMismatch
    case invalidArchive
    case ioFailed
    case cancelled
}
