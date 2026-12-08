import Foundation

/// NovelAI 官方服务驱动：支持标准 SSE 中间帧预览、订阅校验及完整图像工具链。
public struct OfficialNovelAIService: ImageService {
    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public var server: ServerProfile { client.server }
    public var supportsLivePreviewStream: Bool { true }

    public func probeConnection() async throws(APIError) {
        _ = try await client.fetchSubscription()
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
                    Log.network.notice("官方多图第 \(sampleOffset + 1) 张失败，保留已生成的 \(collected.count) 张")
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
        if params.sampleCount <= 1 {
            return try await client.generateImageStream(params)
        }

        let totalCount = params.sampleCount
        let apiClient = client
        return AsyncThrowingStream { continuation in
            let task = Task {
                var completedFinalCount = 0
                do {
                    for sampleOffset in 0..<totalCount {
                        if Task.isCancelled {
                            break
                        }
                        var singleParams = params
                        singleParams.sampleCount = 1
                        if let baseSeed = params.seed {
                            singleParams.seed = ImageGenerationParams.offsetSeed(baseSeed, by: sampleOffset)
                        }
                        do {
                            let singleStream = try await apiClient.generateImageStream(singleParams)
                            var receivedFinalForSample = false
                            for try await event in singleStream {
                                if Task.isCancelled {
                                    break
                                }
                                var remapped = event
                                remapped.sampleIndex = sampleOffset
                                continuation.yield(remapped)
                                if event.isFinal {
                                    receivedFinalForSample = true
                                    completedFinalCount += 1
                                    break
                                }
                            }
                            if Task.isCancelled {
                                break
                            }
                            if !receivedFinalForSample, completedFinalCount == 0 {
                                throw APIError.invalidResponse
                            }
                        } catch {
                            if completedFinalCount > 0 {
                                Log.network.notice(
                                    "官方流式多图第 \(sampleOffset + 1) 张失败，保留已生成的 \(completedFinalCount) 张"
                                )
                                continuation.finish()
                                return
                            }
                            throw error
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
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
