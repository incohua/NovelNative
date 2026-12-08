import Foundation

/// NovelAI 支持的图像生成与局部重绘模型标识（仅保留 V4.5 与 V5 系列；旧版标识通过 `.custom` 兼容解码）。
public enum NovelImageModel: Hashable, Sendable {
    case v5Full
    case v5FullInpainting
    case v5FullMedium
    case v5FullMediumInpainting
    case v5Curated
    case v45Full
    case v45FullInpainting
    case v45Curated
    case v45CuratedInpainting
    /// 供兼容第三方服务与历史图库记录解码使用的自定义模型字符串。
    case custom(String)

    /// 传给 `/ai/generate-image` 等接口的原始模型标识符。
    public var rawIdentifier: String {
        switch self {
        case .v5Full: return "nai-diffusion-5-full"
        case .v5FullInpainting: return "nai-diffusion-5-full-inpainting"
        case .v5FullMedium: return "nai-diffusion-5-full-medium"
        case .v5FullMediumInpainting: return "nai-diffusion-5-full-medium-inpainting"
        case .v5Curated: return "nai-diffusion-5-curated"
        case .v45Full: return "nai-diffusion-4-5-full"
        case .v45FullInpainting: return "nai-diffusion-4-5-full-inpainting"
        case .v45Curated: return "nai-diffusion-4-5-curated"
        case .v45CuratedInpainting: return "nai-diffusion-4-5-curated-inpainting"
        case .custom(let identifier): return identifier
        }
    }

    /// 供前端展示与选择的主要非重绘模型列表（仅包含 V4.5 与 V5 系列）。
    public static let selectableModels: [NovelImageModel] = [
        .v45Full,
        .v45Curated,
        .v5Full,
        .v5FullMedium,
        .v5Curated,
    ]

    /// 是否使用 V4+ 结构化提示词协议（当前支持的 V4.5 与 V5 系列均启用）。
    public var usesV4PromptStructure: Bool {
        true
    }

    /// 是否为 V5 系列模型。
    public var isV5Family: Bool {
        switch self {
        case .v5Full, .v5FullInpainting, .v5FullMedium, .v5FullMediumInpainting, .v5Curated:
            return true
        case .custom(let id):
            return id.contains("nai-diffusion-5")
        default:
            return false
        }
    }

    /// 是否为 V5 Medium 模型（固定 14 步与特定采样器）。
    public var isV5Medium: Bool {
        switch self {
        case .v5FullMedium, .v5FullMediumInpainting:
            return true
        case .custom(let id):
            return id.contains("nai-diffusion-5-full-medium")
        default:
            return false
        }
    }

    /// 是否支持 Anime / Furry 模式（当前支持的 V4.5 与 V5 系列均支持）。
    public var supportsFurryMode: Bool {
        true
    }

    /// 是否支持 Background Dataset 模式（`background dataset, `，官方 V4.5 及 V5 均支持）。
    public var supportsBackgroundDatasetMode: Bool {
        true
    }

    /// 是否支持原生 Alpha 透明背景生成（仅 V5 系列支持）。
    public var supportsTransparentBackground: Bool {
        isV5Family
    }

    /// 是否支持 V5 自动引号 `Text:` 文本渲染预处理（仅 V5 系列支持）。
    public var supportsAutoTextRendering: Bool {
        isV5Family
    }

    /// 是否支持自由归一化坐标定位角色（V5 支持任意 `(x, y)`，V4.5 使用 5×5 离散网格）。
    public var supportsFreeformCharacterCoordinates: Bool {
        isV5Family
    }

    /// 允许携带的最大多角色数量（V5 系列最多 22 位，V4.5 最多 6 位）。
    public var maxCharacterCount: Int {
        isV5Family ? 22 : 6
    }

    /// 官方基础提示词有效上下文 Token 上限（V4.5: ~512 / V5 Curated: ~703 / V5 Full: ~1471）。
    public var estimatedMaxPromptTokens: Int {
        switch self {
        case .v5Full, .v5FullInpainting, .v5FullMedium, .v5FullMediumInpainting:
            return 1_471
        case .v5Curated:
            return 703
        case .v45Full, .v45FullInpainting, .v45Curated, .v45CuratedInpainting:
            return 512
        case .custom(let identifier):
            let lower = identifier.lowercased()
            if lower.contains("nai-diffusion-5") {
                return lower.contains("curated") ? 703 : 1_471
            }
            return 512
        }
    }

    /// 是否支持 Medium / High 强度（仅 V5 Full 及其局部重绘变体）。
    public var supportsEffort: Bool {
        switch self {
        case .v5Full, .v5FullInpainting, .v5FullMedium, .v5FullMediumInpainting:
            return true
        case .custom(let id):
            return id.contains("nai-diffusion-5-full")
        default:
            return false
        }
    }

    /// 是否直接支持 Precise Reference（V5 Full / V5 Curated 通常模式与 V4.5 家族支持；V5 Medium 需先切至通常模式）。
    public var supportsPreciseReferences: Bool {
        switch self {
        case .v5FullMedium, .v5FullMediumInpainting, .v5FullInpainting:
            return false
        case .v45Full, .v45FullInpainting, .v45Curated, .v45CuratedInpainting, .v5Full, .v5Curated, .custom:
            return true
        }
    }

    /// 是否支持局部重绘叠加精准参考（官方仅 V4.5 支持 Reference Inpainting，V5 局部重绘暂不支持）。
    public var supportsPreciseReferenceInpainting: Bool {
        !isV5Family
    }

    /// 是否支持服装参考（Outfit Reference）与同装偏好（Prefer same outfit），仅 V5 通常模式可用。
    public var supportsOutfitReference: Bool {
        isV5Family && !isV5Medium
    }

    /// 是否在精准参考中使用保真度（Fidelity）控制（V4.5 使用；V5 取消 Fidelity 固定传 0）。
    public var supportsPreciseReferenceFidelity: Bool {
        !isV5Family
    }

    /// 精准参考强度滑块上限（V5 为 5.0，V4.5 为 1.0；输入框均支持直接键入负值）。
    public var preciseReferenceStrengthSliderMax: Double {
        isV5Family ? 5.0 : 1.0
    }

    /// 切换强度后的模型：V5 Full 与 V5 Full Medium 互转，其余模型原样返回。
    public func withEffort(medium: Bool) -> NovelImageModel {
        switch self {
        case .v5Full, .v5FullMedium:
            return medium ? .v5FullMedium : .v5Full
        case .v5FullInpainting, .v5FullMediumInpainting:
            return medium ? .v5FullMediumInpainting : .v5FullInpainting
        default:
            return self
        }
    }

    /// 模型选择列表里用来代表该模型的条目：Medium 归并到 V5 Full，强度由单独的开关表达。
    public var pickerRepresentative: NovelImageModel {
        isV5Medium ? withEffort(medium: false) : self
    }

    /// 当执行局部重绘（infill）时自动映射为对应的 `-inpainting` 变体。
    ///
    /// 官方暂无 `nai-diffusion-5-curated-inpainting`，`v5Curated` 按官方口径路由至 `v45CuratedInpainting` 以保留 Curated 边界。
    public var inpaintingVariant: NovelImageModel {
        switch self {
        case .v5Full, .v5FullInpainting: return .v5FullInpainting
        case .v5FullMedium, .v5FullMediumInpainting: return .v5FullMediumInpainting
        case .v5Curated: return .v45CuratedInpainting
        case .v45Full, .v45FullInpainting: return .v45FullInpainting
        case .v45Curated, .v45CuratedInpainting: return .v45CuratedInpainting
        case .custom(let id):
            return id.hasSuffix("-inpainting") ? self : .custom("\(id)-inpainting")
        }
    }

    /// 当执行独立超分（`POST /ai/upscale`）时自动映射为官方支持的 V5 超分模型。
    ///
    /// 官方独立超分接口仅接受 `nai-diffusion-5-full` 与 `nai-diffusion-5-curated`，传入 V4.5 / V5 Medium / `-inpainting` 均会被服务端拒绝。
    public var upscaleVariant: NovelImageModel {
        switch self {
        case .v5Curated:
            return .v5Curated
        case .custom:
            return self
        default:
            return .v5Full
        }
    }

    /// 解析模型标识，未知或已移除的旧版模型字符串统一回退为 `.custom` 以保障历史图库记录安全解码。
    public init(rawIdentifier: String) {
        switch rawIdentifier {
        case "nai-diffusion-5-full": self = .v5Full
        case "nai-diffusion-5-full-inpainting": self = .v5FullInpainting
        case "nai-diffusion-5-full-medium": self = .v5FullMedium
        case "nai-diffusion-5-full-medium-inpainting": self = .v5FullMediumInpainting
        case "nai-diffusion-5-curated": self = .v5Curated
        case "nai-diffusion-4-5-full": self = .v45Full
        case "nai-diffusion-4-5-full-inpainting": self = .v45FullInpainting
        case "nai-diffusion-4-5-curated": self = .v45Curated
        case "nai-diffusion-4-5-curated-inpainting": self = .v45CuratedInpainting
        default: self = .custom(rawIdentifier)
        }
    }
}

extension NovelImageModel: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawIdentifier: raw)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawIdentifier)
    }
}
