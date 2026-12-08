import Foundation

/// 精准参考图配置（Precise Reference / Director Reference），与 Vibe Transfer 互斥，最多支持 16 张自由混搭。
public struct DirectorReference: Codable, Equatable, Hashable, Sendable {
    /// 官方单次请求允许携带的最大精准参考图数量。
    public static let maxCount = 16

    /// UI 与业务逻辑通用的基础参考类别（与「保持原服装」偏好解耦）。
    public enum BaseCategory: String, Codable, CaseIterable, Hashable, Sendable {
        /// 角色参考。
        case character
        /// 角色与画风参考。
        case characterAndStyle
        /// 纯画风参考（V4.5 与 V5 均支持）。
        case style
        /// 服装参考（V5 专属 Outfit Reference）。
        case costume

        /// 对应当前类别在 V5 下「保持原服装（Prefer same outfit）」的官方默认开关状态。
        public var defaultPrefersSameOutfit: Bool {
            self == .characterAndStyle
        }

        /// 当前类别在 V5 下是否支持「保持原服装」开关。
        public var supportsOutfitPreference: Bool {
            self == .character || self == .characterAndStyle
        }

        /// 返回指定模型可选的基础参考类别列表。
        public static func availableCategories(for model: NovelImageModel) -> [BaseCategory] {
            if model.isV5Family {
                return [.characterAndStyle, .character, .style, .costume]
            }
            return [.characterAndStyle, .character, .style]
        }
    }

    /// 对应 OpenAPI `director_reference_descriptions[].caption.base_caption` 的官方线上传参枚举。
    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case character = "character"
        case characterMainOutfit = "character_mainoutfit"
        case style = "style"
        case characterAndStyle = "character&style"
        case characterAndStyleAnyOutfit = "character&style_anyoutfit"
        case costume = "costume"

        /// 是否仅在 V5 模型上直接可用。
        public var isV5Only: Bool {
            switch self {
            case .characterMainOutfit, .characterAndStyleAnyOutfit, .costume:
                return true
            case .character, .style, .characterAndStyle:
                return false
            }
        }

        /// 拆解为基础参考类别，便于 UI 展示与编辑。
        public var baseCategory: BaseCategory {
            switch self {
            case .character, .characterMainOutfit:
                return .character
            case .characterAndStyle, .characterAndStyleAnyOutfit:
                return .characterAndStyle
            case .style:
                return .style
            case .costume:
                return .costume
            }
        }

        /// 拆解「保持原服装（Prefer same outfit）」开关状态。
        public var prefersSameOutfit: Bool {
            switch self {
            case .characterMainOutfit, .characterAndStyle:
                return true
            case .character, .characterAndStyleAnyOutfit, .style, .costume:
                return false
            }
        }

        /// 由基础类别与「保持原服装」偏好按目标模型合成官方线上传参枚举。
        public static func resolved(
            category: BaseCategory,
            prefersSameOutfit: Bool,
            for model: NovelImageModel
        ) -> Kind {
            switch category {
            case .character:
                if model.isV5Family && prefersSameOutfit {
                    return .characterMainOutfit
                }
                return .character
            case .characterAndStyle:
                if model.isV5Family && !prefersSameOutfit {
                    return .characterAndStyleAnyOutfit
                }
                return .characterAndStyle
            case .style:
                return .style
            case .costume:
                return .costume
            }
        }

        /// 映射至指定模型实际可接受的线上传参类别；若该模型不支持（如 V4.5 传入 `.costume`）返回 `nil`。
        public func resolved(for model: NovelImageModel) -> Kind? {
            if model.isV5Family {
                return self
            }
            switch self {
            case .character, .characterMainOutfit:
                return .character
            case .characterAndStyle, .characterAndStyleAnyOutfit:
                return .characterAndStyle
            case .style:
                return .style
            case .costume:
                return nil
            }
        }
    }

    /// 原始或已规整的参考图字节（V4.5 黑边三画布 / V5 97 档比例桶裁切）。
    public var imageData: Data
    public var kind: Kind
    /// 参考强度（V4.5 滑块 `0...1`，V5 滑块 `0...5`，且支持直接输入有限负值）。
    public var strength: Double
    /// V4.5 保真度（Fidelity，`0...1`，线上传 `1.0 - fidelity`；V5 忽略此值并固定传 `0.0`）。
    public var fidelity: Double
    /// 信息提取度（`0...1`，默认 `1.0`）。
    public var informationExtracted: Double
    /// 是否启用该参考图（便于在保留配置与导入导出 `reference_images.zip` 时临时暂停）。
    public var isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case imageData
        case kind
        case strength
        case fidelity
        case informationExtracted
        case isEnabled
    }

    public init(
        imageData: Data,
        kind: Kind = .character,
        strength: Double = 1.0,
        fidelity: Double = 1.0,
        informationExtracted: Double = 1.0,
        isEnabled: Bool = true
    ) {
        self.imageData = imageData
        self.kind = kind
        self.strength = strength.isFinite ? strength : 1.0
        self.fidelity = fidelity.isFinite ? min(max(fidelity, 0.0), 1.0) : 1.0
        self.informationExtracted = informationExtracted.isFinite ? min(max(informationExtracted, 0.0), 1.0) : 1.0
        self.isEnabled = isEnabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawImageData = try container.decode(Data.self, forKey: .imageData)
        let rawKind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .character
        let rawStrength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 1.0
        let rawFidelity = try container.decodeIfPresent(Double.self, forKey: .fidelity) ?? 1.0
        let rawExtracted = try container.decodeIfPresent(Double.self, forKey: .informationExtracted) ?? 1.0
        let rawEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.init(
            imageData: rawImageData,
            kind: rawKind,
            strength: rawStrength,
            fidelity: rawFidelity,
            informationExtracted: rawExtracted,
            isEnabled: rawEnabled
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(imageData, forKey: .imageData)
        try container.encode(kind, forKey: .kind)
        try container.encode(strength, forKey: .strength)
        try container.encode(fidelity, forKey: .fidelity)
        try container.encode(informationExtracted, forKey: .informationExtracted)
        try container.encode(isEnabled, forKey: .isEnabled)
    }
}
