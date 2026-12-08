import Foundation

/// 图像生成动作类型，对应请求顶层 `action` 字段。
public enum ImageGenerationAction: String, Codable, CaseIterable, Sendable {
    case generate
    case img2img
    case infill
}
