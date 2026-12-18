import Foundation

/// 本地放大执行阶段（驱动确定性线性进度条文案）。
nonisolated enum LocalUpscaleStage: Equatable, Sendable {
    case denoising
    case upscaling
    case encoding
}
