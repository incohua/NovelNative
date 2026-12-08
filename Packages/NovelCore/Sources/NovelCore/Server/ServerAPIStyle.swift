import Foundation

/// 服务端对外暴露的图像生成协议类型。
public enum ServerAPIStyle: String, Codable, CaseIterable, Sendable {
    /// NovelAI 官方兼容协议（`/ai/generate-image` 等）。
    case novelAI = "novelai"
    /// OpenAI Images 兼容协议（`/v1/images/generations`）。
    case openAIImages = "openai_images"
}
