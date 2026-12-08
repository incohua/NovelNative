import Foundation

/// AI 大语言模型服务协议，屏蔽底层 OpenAI 兼容 SDK 细节以支持完整单测与可替换实现。
public protocol LLMService: Sendable {
    /// 拉取远端服务端可用模型 ID 列表（`GET /v1/models`）。
    func fetchModels(profile: LLMProfile, apiKey: String) async throws(LLMError) -> [String]

    /// 探测当前配置连通性并返回耗时（秒）。
    func testConnection(profile: LLMProfile, apiKey: String) async throws(LLMError) -> TimeInterval

    /// 执行提示词生成、修正润色或精简去重，并返回清洗后的英文标签串。
    func transformPrompt(
        _ prompt: String,
        action: LLMPromptAction,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String

    /// 使用显式指定的 System Prompt（内置场景覆写或用户自定义预设）执行提示词处理并返回清洗后的英文标签串。
    func transformPrompt(
        _ prompt: String,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String

    /// 按用户临时输入的自然语言修改要求创建或改写提示词（允许当前提示词为空），返回清洗后的单行提示词。
    func transformPromptWithCustomInstruction(
        _ prompt: String,
        instruction: String,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String

    /// 使用多模态视觉模型分析输入图片并反推清洗后的英文提示词标签串。
    func reversePrompt(
        from image: LLMImageInput,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String

    /// 将中文视觉词条或短语快速翻译为规范英文 Danbooru / NovelAI 标签。
    func translateChineseToEnglish(
        _ text: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String
}
