import Foundation

/// 本地算力图像放大的降噪强度挡位（默认关闭以完整保留 NAI 无损原图笔触）。
public enum LocalUpscaleDenoiseLevel: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case off
    case light
    case medium
    case strong

    public var id: String { rawValue }

    /// 对应 1x-FBCNN 的 `quality_factor` 输入值（数值越小去噪/去压缩越强；`.off` 为 `nil` 不执行前置去噪）。
    public var fbcnnQualityFactor: Float? {
        switch self {
        case .off:
            nil
        case .light:
            0.85
        case .medium:
            0.60
        case .strong:
            0.30
        }
    }
}
