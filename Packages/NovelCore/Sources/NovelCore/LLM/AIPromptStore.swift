import Foundation

/// 全局 AI 指令配置与自定义预设列表的持久化协议。
public protocol AIPromptStore: Sendable {
    func loadConfiguration() throws -> AIPromptConfiguration
    func saveConfiguration(_ configuration: AIPromptConfiguration) throws
}
