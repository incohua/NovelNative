import Foundation

/// AI 大模型配置校验与推理调用错误。
public enum LLMError: Error, Equatable, Sendable {
    case emptyName
    case invalidBaseURL
    case insecureScheme
    case missingAPIKey
    case missingModel
    case emptyPrompt
    case emptyPresetName
    case emptySystemPrompt
    case emptyInstruction
    case emptyImageData
    case visionNotSupported
    case unauthorized
    case rateLimited
    case invalidResponse
    case requestFailed(statusCode: Int?)
    case cancelled
}
