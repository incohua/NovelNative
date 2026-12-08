import Foundation
import NovelCore

/// AI 大模型配置编辑草稿（API Key 仅在保存时写入钥匙串；系统指令统一在全局「AI 指令」中管理）。
nonisolated struct LLMProfileDraft: Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var baseURLString: String
    var apiKey: String
    var modelID: String
    var temperature: Double
    var maxTokens: Int
    var isNew: Bool

    static func newProfile() -> LLMProfileDraft {
        LLMProfileDraft(
            id: UUID(),
            name: "",
            baseURLString: "https://api.openai.com/v1",
            apiKey: "",
            modelID: "",
            temperature: LLMProfile.defaultTemperature,
            maxTokens: LLMProfile.defaultMaxTokens,
            isNew: true
        )
    }

    static func existing(_ profile: LLMProfile, apiKey: String) -> LLMProfileDraft {
        LLMProfileDraft(
            id: profile.id,
            name: profile.name,
            baseURLString: profile.baseURLString,
            apiKey: apiKey,
            modelID: profile.modelID,
            temperature: profile.temperature,
            maxTokens: profile.maxTokens,
            isNew: false
        )
    }
}
