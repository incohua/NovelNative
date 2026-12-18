import Foundation

/// 本地算力图像放大预设模式（按画面类型与速度/画质分层，避免向用户暴露底层网络架构名）。
public enum LocalUpscalePreset: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case animeFast
    case animeQuality
    case photoFast
    case photoQuality

    public var id: String { rawValue }

    /// 根据当前预设与目标倍率返回实际执行的主放大模型 ID。
    public func resolvedModelID(for scale: LocalUpscaleScale) -> LocalUpscalerModelID {
        switch (self, scale) {
        case (.animeFast, .x2):
            .hfa2kSpan2x
        case (.animeFast, .x4):
            .nomosUniSpan4x
        case (.animeQuality, .x2):
            .animeSharpV4Fast2x
        case (.animeQuality, .x4):
            .ultraSharpV2Lite4x
        case (.photoFast, .x2), (.photoFast, .x4):
            .nomosUniSpan4x
        case (.photoQuality, .x2), (.photoQuality, .x4):
            .nomosWebPhotoRealPLKSR4x
        }
    }
}
