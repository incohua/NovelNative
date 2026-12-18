import Foundation

/// 本地算力图像放大倍率（仅提供 2x 与 4x 两档标准倍率）。
public enum LocalUpscaleScale: Int, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case x2 = 2
    case x4 = 4

    public var id: Int { rawValue }

    public var label: String {
        "\(rawValue)x"
    }
}
