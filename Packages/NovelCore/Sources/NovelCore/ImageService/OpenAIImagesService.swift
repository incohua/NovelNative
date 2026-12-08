import Foundation

/// OpenAI `/v1/images/generations` 兼容中转驱动：使用标准 JSON 协议与图片 URL / Base64 解码。
public struct OpenAIImagesService: ImageService {
    private struct WireRequest: Encodable {
        var model: String
        var prompt: String
        var negativePrompt: String?
        var size: String
        var n: Int
        var responseFormat: String
        var steps: Int
        var scale: Double
        var sampler: String
        var seed: Int
        var cfgRescale: Double?
        var noiseSchedule: String?

        enum CodingKeys: String, CodingKey {
            case model
            case prompt
            case negativePrompt = "negative_prompt"
            case size
            case n
            case responseFormat = "response_format"
            case steps
            case scale
            case sampler
            case seed
            case cfgRescale = "cfg_rescale"
            case noiseSchedule = "noise_schedule"
        }
    }

    private let client: APIClient

    public init(client: APIClient) {
        self.client = client
    }

    public var server: ServerProfile { client.server }
    public var supportsLivePreviewStream: Bool { false }
    public var supportsVibeTransfer: Bool { false }
    public var supportsDirectorReferences: Bool { false }
    public var supportsImg2Img: Bool { false }
    public var supportsImageTools: Bool { false }

    private var generationsPath: String {
        if client.server.baseURL.path.lowercased().hasSuffix("/v1") {
            return "images/generations"
        }
        return "v1/images/generations"
    }

    public func probeConnection() async throws(APIError) {
        try await client.probeEmptyValidation(at: generationsPath)
    }

    public func generateImages(_ params: ImageGenerationParams) async throws(APIError) -> [GeneratedImage] {
        let totalCount = max(1, params.sampleCount)
        var collected: [GeneratedImage] = []
        collected.reserveCapacity(totalCount)

        for sampleOffset in 0..<totalCount {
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

            let wire = makeWireRequest(from: singleParams)
            let body: Data
            do {
                body = try JSONEncoder().encode(wire)
            } catch {
                throw .invalidResponse
            }

            do {
                let responseData = try await client.send(
                    generationsPath,
                    method: "POST",
                    body: body,
                    contentType: "application/json",
                    accept: "application/json"
                )
                let batch = try await client.resolveImagesPayload(from: responseData)
                for var item in batch {
                    item.index = collected.count
                    collected.append(item)
                }
            } catch {
                if !collected.isEmpty {
                    Log.network.notice("OpenAI 兼容多图第 \(sampleOffset + 1) 张失败，保留已生成的 \(collected.count) 张")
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
        []
    }

    public func encodeVibe(_ request: EncodeVibeRequest) async throws(APIError) -> Data {
        throw .http(status: 501, message: nil)
    }

    public func augmentImage(_ request: AugmentImageRequest) async throws(APIError) -> [GeneratedImage] {
        throw .http(status: 501, message: nil)
    }

    public func upscaleImage(_ request: UpscaleRequest) async throws(APIError) -> [GeneratedImage] {
        throw .http(status: 501, message: nil)
    }

    private func makeWireRequest(from params: ImageGenerationParams) -> WireRequest {
        let isV5 = params.model.isV5Family
        let isV5Medium = params.model.isV5Medium
        let (width, height) = params.resolution.dimensions
        let effectiveSteps = isV5Medium ? 14 : params.steps
        let effectiveSampler = isV5Medium ? ImageSampler.eulerAncestral : params.sampler
        let effectiveUC = isV5Medium ? UndesiredContentPreset.heavy : params.ucPreset

        var composedPrompt = PromptTagParser.strippingDisabledTags(from: params.basePrompt(for: params.model))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedQuality = params.qualityTagPreset.resolved(for: params.model)
        if let quality = UndesiredContentPreset.qualityTags(for: params.model, preset: resolvedQuality) {
            composedPrompt = composedPrompt.isEmpty ? quality : "\(composedPrompt), \(quality)"
        }

        let baseNegative =
            isV5Medium
            ? ""
            : PromptTagParser.strippingDisabledTags(from: params.negativePrompt)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        let composedNegative: String
        if let prefix = effectiveUC.promptPrefix(for: params.model) {
            composedNegative = baseNegative.isEmpty ? prefix : "\(prefix), \(baseNegative)"
        } else {
            composedNegative = baseNegative
        }

        return WireRequest(
            model: params.model.rawIdentifier,
            prompt: composedPrompt,
            negativePrompt: composedNegative.isEmpty ? nil : composedNegative,
            size: "\(width)x\(height)",
            n: 1,
            responseFormat: "url",
            steps: effectiveSteps,
            scale: params.scale,
            sampler: effectiveSampler.rawValue,
            seed: params.seed.map { Int($0) } ?? -1,
            cfgRescale: isV5Medium ? nil : params.cfgRescale,
            noiseSchedule: isV5 ? nil : params.noiseSchedule.rawValue
        )
    }
}
