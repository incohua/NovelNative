import Foundation
import Synchronization

/// 测试和 SwiftUI 预览用的内存实现，线程安全。
public final class InMemoryCredentialStore: CredentialStore {
    private let tokens: Mutex<[UUID: String]>

    public init(tokens: [UUID: String] = [:]) {
        self.tokens = Mutex(tokens)
    }

    public func token(for serverID: UUID) throws(CredentialStoreError) -> String? {
        tokens.withLock { $0[serverID] }
    }

    public func setToken(_ token: String?, for serverID: UUID) throws(CredentialStoreError) {
        tokens.withLock { $0[serverID] = token }
    }
}
