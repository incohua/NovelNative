import Foundation
import Synchronization

/// 预览与单元测试用的纯内存 AI 指令配置存储。
public final class InMemoryAIPromptStore: AIPromptStore, Sendable {
    private let state: Mutex<AIPromptConfiguration>

    public init(configuration: AIPromptConfiguration = AIPromptConfiguration()) {
        self.state = Mutex(configuration)
    }

    public func loadConfiguration() throws -> AIPromptConfiguration {
        state.withLock { $0 }
    }

    public func saveConfiguration(_ configuration: AIPromptConfiguration) throws {
        state.withLock { $0 = configuration }
    }
}
