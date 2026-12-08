import Foundation

extension OpenAILLMClient {
    public func reversePrompt(
        from image: LLMImageInput,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        guard !image.data.isEmpty else {
            throw .emptyImageData
        }
        let trimmedSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSystem.isEmpty else {
            throw .emptySystemPrompt
        }

        let trimmedModel = profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw .missingModel
        }

        let trimmedKey = try validatedAPIKey(apiKey)
        let endpoint = try profile.endpointComponents()
        let tokenBudget = max(LLMProfile.clampMaxTokens(profile.maxTokens), Self.minimumVisionMaxTokens)

        let rawContent = try await executeChatCompletion(
            messages: [
                ChatMessagePayload(role: "system", content: trimmedSystem),
                ChatMessagePayload(
                    role: "user",
                    multimodalText: Self.defaultVisionUserPrompt,
                    image: image
                ),
            ],
            model: trimmedModel,
            maxTokens: tokenBudget,
            temperature: LLMProfile.clampTemperature(profile.temperature),
            requireTextContent: true,
            endpoint: endpoint,
            apiKey: trimmedKey
        )

        let cleaned = Self.sanitizePromptOutput(rawContent)
        guard !cleaned.isEmpty else {
            Log.network.notice("LLM 看图反推响应清洗后为空")
            throw .invalidResponse
        }
        Log.network.debug("LLM 看图反推完成，图片字节数: \(image.data.count, privacy: .public)")
        return cleaned
    }

    internal static func isVisionUnsupportedResponse(data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let errorDict = json["error"] as? [String: Any],
                let message = errorDict["message"] as? String,
                isVisionUnsupportedMessage(message)
            {
                return true
            }
            if let message = json["message"] as? String, isVisionUnsupportedMessage(message) {
                return true
            }
            if let detail = json["detail"] as? String, isVisionUnsupportedMessage(detail) {
                return true
            }
        }
        if let rawText = String(data: data.prefix(2_048), encoding: .utf8),
            isVisionUnsupportedMessage(rawText)
        {
            return true
        }
        return false
    }

    internal static func isVisionUnsupportedMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        let signals = [
            "image_url",
            "does not support image",
            "doesn't support image",
            "not support image",
            "support image input",
            "images are not supported",
            "image is not supported",
            "image input",
            "support vision",
            "vision is not",
            "vision not supported",
            "vision unsupported",
            "not a vision model",
            "not a multimodal",
            "does not support multimodal",
            "cannot read image",
            "cannot process image",
            "unsupported content type",
            "unknown variant `image",
            "expected a string",
            "must be a string",
            "expected one of a string",
        ]
        return signals.contains { lower.contains($0) }
    }
}
