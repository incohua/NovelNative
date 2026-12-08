import Foundation

extension APIClient {
    /// 调用 `/ai/augment-image` 执行 Director Tools 图像处理。
    public func augmentImage(_ request: AugmentImageRequest) async throws(APIError) -> [GeneratedImage] {
        let body: Data
        do {
            body = try JSONEncoder().encode(request)
        } catch {
            throw .invalidResponse
        }

        let data = try await send("ai/augment-image", method: "POST", body: body)
        var images = try await resolveImagesPayload(from: data)
        // 官方 `bg-removal` 固定按顺序返回 3 张阶段图：Masked / Generated / Blend
        if request.reqType == .backgroundRemoval && images.count == 3 {
            let variants: [GeneratedImageVariant] = [.masked, .generated, .blend]
            for index in images.indices {
                images[index].variant = variants[index]
            }
        }
        return images
    }

    /// 调用 `/ai/encode-vibe` 将参考图编码为二进制 Vibe 向量数据。
    public func encodeVibe(_ request: EncodeVibeRequest) async throws(APIError) -> Data {
        let body: Data
        do {
            body = try JSONEncoder().encode(request)
        } catch {
            throw .invalidResponse
        }

        return try await send("ai/encode-vibe", method: "POST", body: body)
    }

    /// 调用 `/ai/upscale` 放大图片。
    public func upscaleImage(
        _ request: UpscaleRequest,
        acceptJSON: Bool = false
    ) async throws(APIError) -> [GeneratedImage] {
        let body: Data
        do {
            body = try JSONEncoder().encode(request)
        } catch {
            throw .invalidResponse
        }

        let data = try await send(
            "ai/upscale",
            method: "POST",
            body: body,
            accept: acceptJSON ? "application/json" : nil
        )
        return try await resolveImagesPayload(from: data)
    }
}
