import Foundation

/// 统一的图像生成与周边能力服务协议，屏蔽官方 SSE、NovelAI 兼容中转与 OpenAI `/v1/images` 之间的协议差异。
public protocol ImageService: Sendable {
    var server: ServerProfile { get }
    /// 当前服务是否提供带实时中间帧的流式生图。
    var supportsLivePreviewStream: Bool { get }
    /// 当前服务是否支持 Vibe Transfer 编码与参考注入。
    var supportsVibeTransfer: Bool { get }
    /// 当前服务是否支持角色参考图（Director Reference）。
    var supportsDirectorReferences: Bool { get }
    /// 当前服务是否支持图生图与局部重绘。
    var supportsImg2Img: Bool { get }
    /// 当前服务是否支持 4x 放大与 Director 精修工具。
    var supportsImageTools: Bool { get }

    func probeConnection() async throws(APIError)
    func generateImages(_ params: ImageGenerationParams) async throws(APIError) -> [GeneratedImage]
    func generateImageStream(
        _ params: ImageGenerationParams
    ) async throws(APIError) -> AsyncThrowingStream<ImageStreamEvent, any Error>
    func suggestTags(
        prompt: String,
        model: NovelImageModel,
        language: TagSuggestionLanguage
    ) async throws(APIError) -> [TagSuggestion]
    func encodeVibe(_ request: EncodeVibeRequest) async throws(APIError) -> Data
    func augmentImage(_ request: AugmentImageRequest) async throws(APIError) -> [GeneratedImage]
    func upscaleImage(_ request: UpscaleRequest) async throws(APIError) -> [GeneratedImage]
}

extension ImageService {
    public var supportsVibeTransfer: Bool { server.supportsVibeTransfer }
    public var supportsDirectorReferences: Bool { server.supportsDirectorReferences }
    public var supportsImg2Img: Bool { server.supportsImg2Img }
    public var supportsImageTools: Bool { server.supportsImageTools }
}
