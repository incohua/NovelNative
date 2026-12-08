import Foundation
import Synchronization

/// 基于 `UserDefaults` 的服务端列表持久化实现；仅保存非敏感的服务端名称与 HTTPS 地址。
public final class UserDefaultsServerProfileStore: ServerProfileStore, Sendable {
    private let suiteName: String?
    private let customProfilesKey: String
    private let selectedServerIDKey: String
    private let lock = Mutex(())

    public init(
        suiteName: String? = nil,
        keyPrefix: String = "com.incohua.novelnative.servers"
    ) {
        self.suiteName = suiteName
        self.customProfilesKey = "\(keyPrefix).custom"
        self.selectedServerIDKey = "\(keyPrefix).selectedID"
    }

    public func customProfiles() throws -> [ServerProfile] {
        lock.withLock { _ in
            let defaults = userDefaults()
            guard let data = defaults.data(forKey: customProfilesKey) else {
                return []
            }
            do {
                let decoded = try JSONDecoder().decode(LossyDecodableArray<ServerProfile>.self, from: data)
                if decoded.droppedCount > 0 {
                    Log.storage.error("读取服务端列表时跳过 \(decoded.droppedCount, privacy: .public) 条损坏记录")
                }
                return decoded.elements
            } catch {
                Log.storage.error("读取服务端列表失败，已降级为空数组: \(String(describing: error))")
                return []
            }
        }
    }

    public func saveCustomProfiles(_ profiles: [ServerProfile]) throws {
        try lock.withLock { _ in
            let filtered = profiles.filter { $0.id != ServerProfile.official.id }
            let data = try JSONEncoder().encode(filtered)
            let defaults = userDefaults()
            defaults.set(data, forKey: customProfilesKey)
        }
    }

    public func selectedServerID() -> UUID {
        lock.withLock { _ in
            let defaults = userDefaults()
            guard let raw = defaults.string(forKey: selectedServerIDKey),
                let id = UUID(uuidString: raw)
            else {
                return ServerProfile.official.id
            }
            return id
        }
    }

    public func setSelectedServerID(_ id: UUID) {
        lock.withLock { _ in
            userDefaults().set(id.uuidString, forKey: selectedServerIDKey)
        }
    }

    private func userDefaults() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }
}
