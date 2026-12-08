import Foundation

/// 复用已配置的 OpenAI 兼容 AI 大模型执行中译英标签翻译。
public struct LLMPromptTranslator: PromptTranslationEngine, Sendable {
    public let kind: TranslationEngineKind = .llm

    private let llmService: any LLMService
    private let profileStore: any LLMProfileStore
    private let credentials: any CredentialStore

    public init(
        llmService: any LLMService,
        profileStore: any LLMProfileStore,
        credentials: any CredentialStore
    ) {
        self.llmService = llmService
        self.profileStore = profileStore
        self.credentials = credentials
    }

    public func translateChineseToEnglish(_ text: String) async throws(TranslationError) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .emptyText
        }

        let profile: LLMProfile?
        do {
            profile = try profileStore.activeProfile()
        } catch {
            throw .missingCredentials
        }

        guard let profile, !profile.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .missingCredentials
        }

        let apiKey =
            (try? credentials.token(for: profile.id))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !apiKey.isEmpty else {
            throw .missingCredentials
        }

        do {
            return try await llmService.translateChineseToEnglish(trimmed, profile: profile, apiKey: apiKey)
        } catch .cancelled {
            throw .cancelled
        } catch .unauthorized {
            throw .unauthorized
        } catch .rateLimited {
            throw .rateLimited
        } catch .missingAPIKey, .missingModel {
            throw .missingCredentials
        } catch .invalidResponse {
            throw .invalidResponse
        } catch .requestFailed(let statusCode) {
            throw .requestFailed(statusCode: statusCode)
        } catch {
            throw .requestFailed(statusCode: nil)
        }
    }
}
