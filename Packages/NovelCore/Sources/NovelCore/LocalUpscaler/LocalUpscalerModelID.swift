import Foundation

/// 托管于 GitHub Release `upscaler-models-v1` 的预转换 Core ML 模型强类型标识。
public enum LocalUpscalerModelID: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case hfa2kSpan2x = "2x-HFA2k-SPAN"
    case nomosUniSpan4x = "4x-NomosUni-SPAN"
    case animeSharpV4Fast2x = "2x-AnimeSharpV4-Fast"
    case ultraSharpV2Lite4x = "4x-UltraSharpV2-Lite"
    case nomosWebPhotoRealPLKSR4x = "4x-NomosWebPhoto-RealPLKSR"
    case fbcnnDenoise1x = "1x-FBCNN"

    public var id: String { rawValue }

    public var isDenoiser: Bool {
        self == .fbcnnDenoise1x
    }
}
