import Foundation

/// 单个按需下载 Core ML 超分模型的本地生命周期状态。
public enum LocalUpscalerModelStatus: Equatable, Sendable {
    case notInstalled
    case downloading(progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying
    case installed(bytes: Int64)
    case failed(LocalUpscalerModelError)

    public var isInstalled: Bool {
        if case .installed = self {
            return true
        }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .downloading, .verifying:
            true
        case .notInstalled, .installed, .failed:
            false
        }
    }
}
