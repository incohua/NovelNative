import Foundation

/// 按需数据包下载、校验、解压与安装错误。
public enum CooccurrenceDataPackError: Error, Equatable, Sendable {
    case networkFailed
    case downloadInterrupted
    case httpFailed(Int)
    case checksumMismatch
    case corruptedGzip
    case corruptedDatabase
    case installationFailed
    case cancelled
    case ioFailed
}
