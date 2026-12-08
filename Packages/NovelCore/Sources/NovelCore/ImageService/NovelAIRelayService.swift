import Foundation

/// NovelAI 兼容格式第三方中转驱动：默认走标准同步 `/ai/generate-image`（ZIPFoundation 解包或外链下载），
/// 多张生成自动按 `n_samples = 1` 串行请求，避免误调非 SSE 假流式接口或触发批量限制。
public struct NovelAIRelayService: ImageService {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public var server: ServerProfile { client.server }
    public var supportsLivePreviewStream: Bool { false }

    public func probeConnection() async throws(APIError) {
        try await client.probeEmptyValidation(at: "ai/generate-image")
    }

    public func generateImages(_ params: ImageGenerationParams) async throws(APIError) -> [GeneratedImage] {
        if params.sampleCount <= 1 {
            return try await client.generateImages(params)
        }

        var collected: [GeneratedImage] = []
        collected.reserveCapacity(params.sampleCount)
        for sampleOffset in 0..<params.sampleCount {
            if Task.isCancelled {
                if !collected.isEmpty {
                    return collected
                }
                throw .transport(.cancelled)
            }
            var singleParams = params
            singleParams.sampleCount = 1
            if let baseSeed = params.seed {
                singleParams.seed = ImageGenerationParams.offsetSeed(baseSeed, by: sampleOffset)
            }
            do {
                let batch = try await client.generateImages(singleParams)
                for var item in batch {
                    item.index = collected.count
                    collected.append(item)
                }
            } catch {
                if !collected.isEmpty {
                    Log.network.notice("中转多图第 \(sampleOffset + 1) 张失败，保留已生成的 \(collected.count) 张")
                    return collected
                }
                throw error
            }
        }
        return collected
    }

    public func generateImageStream(
        _ params: ImageGenerationParams
    ) async throws(APIError) -> AsyncThrowingStream<ImageStreamEvent, any Error> {
        let images = try await generateImages(params)
        return AsyncThrowingStream { continuation in
            for image in images {
                continuation.yield(
                    ImageStreamEvent(
                        kind: .final,
                        sampleIndex: image.index,
                        stepIndex: params.steps,
                        generationID: "",
                        sigma: nil,
                        imageData: image.data,
                        format: image.format
                    )
                )
            }
            continuation.finish()
        }
    }

    public func suggestTags(
        prompt: String,
        model: NovelImageModel,
        language: TagSuggestionLanguage
    ) async throws(APIError) -> [TagSuggestion] {
        try await client.suggestTags(prompt: prompt, model: model, language: language)
    }

    public func encodeVibe(_ request: EncodeVibeRequest) async throws(APIError) -> Data {
        try await client.encodeVibe(request)
    }

    public func augmentImage(_ request: AugmentImageRequest) async throws(APIError) -> [GeneratedImage] {
        try await client.augmentImage(request)
    }

    public func upscaleImage(_ request: UpscaleRequest) async throws(APIError) -> [GeneratedImage] {
        try await client.upscaleImage(request)
    }
}
