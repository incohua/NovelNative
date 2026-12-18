import Foundation

extension APIClient {
    /// 调用 `/ai/generate-image` 生成图像，自动解码 ZIP（`ZIPFoundation`）、JSON Base64、裸图或外链图片 URL。
    public func generateImages(
        _ params: ImageGenerationParams,
        acceptJSON: Bool = false
    ) async throws(APIError) -> [GeneratedImage] {
        let payload = ImageGenerationRequest(params: params)
        let body: Data
        do {
            body = try JSONEncoder().encode(payload)
        } catch {
            throw .invalidResponse
        }

        let responseData = try await send(
            "ai/generate-image",
            method: "POST",
            body: body,
            contentType: "application/json",
            accept: acceptJSON ? "application/json" : nil
        )
        return try await resolveImagesPayload(from: responseData)
    }

    /// 调用 `/ai/generate-image-stream` 进行标准 SSE 流式图像生成（由 `mattt/EventSource` 解析）。
    public func generateImageStream(
        _ params: ImageGenerationParams
    ) async throws(APIError) -> AsyncThrowingStream<ImageStreamEvent, any Error> {
        let payload = ImageGenerationRequest(params: params, stream: .sse)
        let body: Data
        do {
            body = try JSONEncoder().encode(payload)
        } catch {
            throw .invalidResponse
        }

        let firstFrameInterval = PerformanceSignposter.beginSSEFirstFrame()
        let chunkStream: AsyncThrowingStream<Data, any Error>
        do {
            chunkStream = try await sendStream(
                "ai/generate-image-stream",
                method: "POST",
                body: body,
                contentType: "application/json",
                accept: "text/event-stream"
            )
        } catch {
            PerformanceSignposter.endSSEFirstFrame(firstFrameInterval, receivedFrame: false)
            throw error
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                let parser = SSELineParser()
                var didEmitFirstFrame = false
                defer {
                    if !didEmitFirstFrame {
                        PerformanceSignposter.endSSEFirstFrame(firstFrameInterval, receivedFrame: false)
                    }
                }
                do {
                    for try await chunk in chunkStream {
                        let events = try await parser.append(chunk)
                        for event in events {
                            if !didEmitFirstFrame {
                                didEmitFirstFrame = true
                                PerformanceSignposter.endSSEFirstFrame(firstFrameInterval, receivedFrame: true)
                            }
                            continuation.yield(event)
                        }
                    }
                    let trailing = try await parser.finish()
                    for event in trailing {
                        if !didEmitFirstFrame {
                            didEmitFirstFrame = true
                            PerformanceSignposter.endSSEFirstFrame(firstFrameInterval, receivedFrame: true)
                        }
                        continuation.yield(event)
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

    func resolveImagesPayload(from responseData: Data) async throws(APIError) -> [GeneratedImage] {
        do {
            return try ImagePayloadDecoder.decodeImages(from: responseData)
        } catch let decodeError {
            guard let remoteURLs = ImagePayloadDecoder.extractRemoteImageURLs(from: responseData),
                !remoteURLs.isEmpty
            else {
                throw decodeError
            }

            var downloaded: [GeneratedImage] = []
            downloaded.reserveCapacity(remoteURLs.count)
            for (index, url) in remoteURLs.enumerated() {
                let imageBytes = try await fetchRemoteImageData(from: url)
                guard let format = ImagePayloadDecoder.detectImageFormat(in: imageBytes) else {
                    throw .invalidResponse
                }
                downloaded.append(
                    GeneratedImage(data: imageBytes, index: index, seed: nil, format: format)
                )
            }
            return downloaded
        }
    }
}
