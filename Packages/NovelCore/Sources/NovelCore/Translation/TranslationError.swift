import Foundation

/// 多引擎快速翻译执行错误。
public enum TranslationError: Error, Equatable, Sendable {
    case emptyText
    case unavailable
    case missingCredentials
    case unauthorized
    case rateLimited
    case invalidResponse
    case timedOut
    case requestFailed(statusCode: Int?)
    case cancelled
}
