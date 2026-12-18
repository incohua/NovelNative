import Foundation
import NovelCore

/// 本地 Core ML 图像放大过程中的强类型错误。
nonisolated enum LocalUpscaleError: Error, Equatable, Sendable {
    case exceedsDeviceLimit(maxPixels: Int)
    case invalidSourceImage
    case modelNotInstalled(LocalUpscalerModelID)
    case modelDownloadFailed(LocalUpscalerModelError)
    case modelCompilationFailed
    case inferenceFailed
    case outputEncodingFailed
    case cancelled
}
