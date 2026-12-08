import Foundation
import Synchronization

/// 预览与测试用的纯内存 AI 模型配置存储。
public final class InMemoryLLMProfileStore: LLMProfileStore, Sendable {
    private struct State: Sendable {
        var profiles: [LLMProfile]
        var activeProfileID: UUID?
        var visionProfileID: UUID?
    }

    private let state: Mutex<State>

    public init(
        profiles: [LLMProfile] = [],
        activeProfileID: UUID? = nil,
        visionProfileID: UUID? = nil
    ) {
        let resolvedActive = activeProfileID ?? profiles.first?.id
        self.state = Mutex(
            State(
                profiles: profiles,
                activeProfileID: resolvedActive,
                visionProfileID: visionProfileID
            )
        )
    }

    public func profiles() throws -> [LLMProfile] {
        state.withLock { $0.profiles }
    }

    public func saveProfiles(_ profiles: [LLMProfile]) throws {
        state.withLock { $0.profiles = profiles }
    }

    public func activeProfileID() -> UUID? {
        state.withLock { $0.activeProfileID }
    }

    public func setActiveProfileID(_ id: UUID?) {
        state.withLock { $0.activeProfileID = id }
    }

    public func visionProfileID() -> UUID? {
        state.withLock { $0.visionProfileID }
    }

    public func setVisionProfileID(_ id: UUID?) {
        state.withLock { $0.visionProfileID = id }
    }
}
