import Foundation

extension OpenAILLMClient {
    public func transformPrompt(
        _ prompt: String,
        action: LLMPromptAction,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        let customSystem = profile.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemPrompt =
            customSystem.isEmpty
            ? action.defaultSystemPrompt(isNegative: isNegative)
            : customSystem
        let cleaned = try await executePromptTransform(
            userContent: prompt,
            allowEmptyUserContent: false,
            systemPrompt: systemPrompt,
            profile: profile,
            apiKey: apiKey
        )
        Log.network.debug("LLM 提示词处理完成，动作: \(action.rawValue, privacy: .public)")
        return cleaned
    }

    public func transformPrompt(
        _ prompt: String,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        let trimmedSystem = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSystem.isEmpty else {
            throw .emptySystemPrompt
        }
        let cleaned = try await executePromptTransform(
            userContent: prompt,
            allowEmptyUserContent: false,
            systemPrompt: trimmedSystem,
            profile: profile,
            apiKey: apiKey
        )
        Log.network.debug("LLM 自定义系统指令提示词处理完成")
        return cleaned
    }

    public func transformPromptWithCustomInstruction(
        _ prompt: String,
        instruction: String,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        let trimmedInstruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInstruction.isEmpty else {
            throw .emptyInstruction
        }

        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let userMessage: String
        if trimmedPrompt.isEmpty {
            userMessage = "Instruction:\n\(trimmedInstruction)"
        } else {
            userMessage = "Current prompt:\n\(trimmedPrompt)\n\nInstruction:\n\(trimmedInstruction)"
        }

        let cleaned = try await executePromptTransform(
            userContent: userMessage,
            allowEmptyUserContent: true,
            systemPrompt: AIPromptScenario.customInstructionSystemPrompt(isNegative: isNegative),
            profile: profile,
            apiKey: apiKey
        )
        Log.network.debug("LLM 临时自定义指令提示词处理完成")
        return cleaned
    }

    private func executePromptTransform(
        userContent: String,
        allowEmptyUserContent: Bool,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        let trimmedInput = userContent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !allowEmptyUserContent && trimmedInput.isEmpty {
            throw .emptyPrompt
        }

        let trimmedModel = profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw .missingModel
        }

        let trimmedKey = try validatedAPIKey(apiKey)
        let endpoint = try profile.endpointComponents()

        let rawContent = try await executeChatCompletion(
            messages: [
                ChatMessagePayload(role: "system", content: systemPrompt),
                ChatMessagePayload(role: "user", content: trimmedInput),
            ],
            model: trimmedModel,
            maxTokens: LLMProfile.clampMaxTokens(profile.maxTokens),
            temperature: LLMProfile.clampTemperature(profile.temperature),
            requireTextContent: true,
            endpoint: endpoint,
            apiKey: trimmedKey
        )

        let cleaned = Self.sanitizePromptOutput(rawContent)
        guard !cleaned.isEmpty else {
            Log.network.notice("LLM 提示词响应清洗后为空")
            throw .invalidResponse
        }
        return cleaned
    }

    public func translateChineseToEnglish(
        _ text: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        let trimmedInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedInput.isEmpty else {
            throw .emptyPrompt
        }

        let trimmedModel = profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw .missingModel
        }

        let trimmedKey = try validatedAPIKey(apiKey)
        let endpoint = try profile.endpointComponents()
        let tokenBudget = max(LLMProfile.clampMaxTokens(profile.maxTokens), Self.minimumTranslationMaxTokens)

        let rawContent = try await executeChatCompletion(
            messages: [
                ChatMessagePayload(role: "system", content: LLMPromptAction.translationSystemPrompt),
                ChatMessagePayload(role: "user", content: trimmedInput),
            ],
            model: trimmedModel,
            maxTokens: tokenBudget,
            temperature: 0.2,
            requireTextContent: true,
            endpoint: endpoint,
            apiKey: trimmedKey
        )

        let cleaned = Self.sanitizeTranslationOutput(rawContent)
        guard !cleaned.isEmpty else {
            Log.network.notice("LLM 翻译响应清洗后为空")
            throw .invalidResponse
        }
        Log.network.debug("LLM 中译英完成")
        return cleaned
    }
}
