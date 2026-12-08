import Foundation

/// NovelAI 模型枚举与官方 `.naiv4vibe` 文件 `encodings` 模型键的双向映射。
public enum VibeModelKey {
    public static let v45Full = "v4-5full"
    public static let v45Curated = "v4-5curated"
    public static let v4Full = "v4full"
    public static let v4Curated = "v4curated"

    /// 返回给定模型对应的 `.naiv4vibe` 模型键；不支持 Vibe Transfer 的 V5 系列返回 `nil`。
    public static func key(for model: NovelImageModel) -> String? {
        switch model {
        case .v45Full, .v45FullInpainting:
            return v45Full
        case .v45Curated, .v45CuratedInpainting:
            return v45Curated
        case .custom(let raw):
            switch raw {
            case "nai-diffusion-4-5-full", "nai-diffusion-4-5-full-inpainting":
                return v45Full
            case "nai-diffusion-4-5-curated", "nai-diffusion-4-5-curated-inpainting":
                return v45Curated
            case "nai-diffusion-4-full", "nai-diffusion-4-full-inpainting":
                return v4Full
            case "nai-diffusion-4-curated", "nai-diffusion-4-curated-inpainting":
                return v4Curated
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// 将 `.naiv4vibe` 模型键映射回 `NovelImageModel`。
    public static func model(forKey key: String) -> NovelImageModel? {
        switch key {
        case v45Full:
            return .v45Full
        case v45Curated:
            return .v45Curated
        case v4Full:
            return .custom("nai-diffusion-4-full")
        case v4Curated:
            return .custom("nai-diffusion-4-curated")
        default:
            return nil
        }
    }
}
