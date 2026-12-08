import Foundation

/// 用户自定义的可复用 AI 系统指令预设（跨所有 AI 模型配置共享）。
public struct AIPromptPreset: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: AIPromptPresetKind
    public var systemPrompt: String
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        kind: AIPromptPresetKind,
        systemPrompt: String,
        updatedAt: Date = Date.now
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.systemPrompt = systemPrompt
        self.updatedAt = updatedAt
    }

    /// 校验并修剪预设名称与系统指令正文。
    public static func validated(
        id: UUID = UUID(),
        name: String,
        kind: AIPromptPresetKind,
        systemPrompt: String,
        updatedAt: Date = Date.now
    ) throws(LLMError) -> AIPromptPreset {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw .emptyPresetName
        }

        let trimmedPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw .emptySystemPrompt
        }

        return AIPromptPreset(
            id: id,
            name: trimmedName,
            kind: kind,
            systemPrompt: trimmedPrompt,
            updatedAt: updatedAt
        )
    }
}
