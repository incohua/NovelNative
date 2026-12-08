import Foundation

/// 按需共现预测数据包的当前安装状态。
public enum CooccurrenceDataPackStatus: Equatable, Sendable {
    case notInstalled
    case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying
    case installed(bytes: Int64, version: String)
    case failed(CooccurrenceDataPackError)

    public var isInstalled: Bool {
        if case .installed = self {
            return true
        }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying:
            return true
        case .notInstalled, .installed, .failed:
            return false
        }
    }
}
