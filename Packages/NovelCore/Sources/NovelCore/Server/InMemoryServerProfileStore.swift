import Foundation
import Synchronization

/// 内存中的服务端列表存储实现，专用于 SwiftUI 预览与单元测试。
public final class InMemoryServerProfileStore: ServerProfileStore, Sendable {
    private struct State {
        var custom: [ServerProfile] = []
        var selectedID: UUID = ServerProfile.official.id
    }

    private let state = Mutex(State())

    public init(
        customProfiles: [ServerProfile] = [],
        selectedServerID: UUID = ServerProfile.official.id
    ) {
        let filtered = customProfiles.filter { $0.id != ServerProfile.official.id }
        self.state.withLock {
            $0.custom = filtered
            $0.selectedID = selectedServerID
        }
    }

    public func customProfiles() throws -> [ServerProfile] {
        state.withLock { $0.custom }
    }

    public func saveCustomProfiles(_ profiles: [ServerProfile]) throws {
        let filtered = profiles.filter { $0.id != ServerProfile.official.id }
        state.withLock { $0.custom = filtered }
    }

    public func selectedServerID() -> UUID {
        state.withLock { $0.selectedID }
    }

    public func setSelectedServerID(_ id: UUID) {
        state.withLock { $0.selectedID = id }
    }
}
