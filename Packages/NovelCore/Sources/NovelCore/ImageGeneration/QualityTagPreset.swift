import Foundation

/// 质量增强词档位（V5 支持标准与轻量两档；V4.5 仅支持关闭与标准，选择轻量时自动按标准处理）。
public enum QualityTagPreset: String, Codable, CaseIterable, Sendable {
    case off
    case standard
    case light

    /// 是否开启质量增强词。
    public var isEnabled: Bool {
        self != .off
    }

    /// 对应 OpenAPI `parameters.tag_hint_qt` 枚举值（0 关闭、1 标准、3 轻量）。
    public var wireTagHint: Int {
        switch self {
        case .off: return 0
        case .standard: return 1
        case .light: return 3
        }
    }

    /// 从官方元数据 `tag_hint_qt` 还原质量词档位。
    public init?(wireTagHint: Int) {
        switch wireTagHint {
        case 0: self = .off
        case 1: self = .standard
        case 3: self = .light
        default: return nil
        }
    }

    /// 按目标模型归一到该模型实际支持的档位（V4.5 将 `.light` 归一为 `.standard`）。
    public func resolved(for model: NovelImageModel) -> QualityTagPreset {
        if self == .light && !model.isV5Family {
            return .standard
        }
        return self
    }
}
