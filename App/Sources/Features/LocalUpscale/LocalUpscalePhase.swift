import Foundation

/// 单次本地放大会话的互斥状态机（严禁使用平行 Bool/Optional 拼凑）。
nonisolated enum LocalUpscalePhase: Equatable, Sendable {
    case idle
    case downloadingModels(modelTitle: String, progress: Double)
    case preparingModel
    case processing(stage: LocalUpscaleStage, progress: Double)
    case failed(message: String)

    var isRunning: Bool {
        switch self {
        case .downloadingModels, .preparingModel, .processing:
            true
        case .idle, .failed:
            false
        }
    }
}
