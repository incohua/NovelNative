import Foundation
import Synchronization

/// 基于 `UserDefaults` 的 AI 模型配置列表持久化实现（绝不保存 API Key）。
public final class UserDefaultsLLMProfileStore: LLMProfileStore, Sendable {
    private let suiteName: String?
    private let profilesKey: String
    private let activeProfileIDKey: String
    private let visionProfileIDKey: String
    private let lock = Mutex(())

    public init(
        suiteName: String? = nil,
        keyPrefix: String = "com.incohua.novelnative.llm"
    ) {
        self.suiteName = suiteName
        self.profilesKey = "\(keyPrefix).profiles"
        self.activeProfileIDKey = "\(keyPrefix).activeID"
        self.visionProfileIDKey = "\(keyPrefix).visionID"
    }

    public func profiles() throws -> [LLMProfile] {
        lock.withLock { _ in
            let defaults = userDefaults()
            guard let data = defaults.data(forKey: profilesKey) else {
                return []
            }
            do {
                let decoded = try JSONDecoder().decode(LossyDecodableArray<LLMProfile>.self, from: data)
                if decoded.droppedCount > 0 {
                    Log.storage.error("读取 AI 模型配置时跳过 \(decoded.droppedCount, privacy: .public) 条损坏记录")
                }
                return decoded.elements
            } catch {
                Log.storage.error("读取 AI 模型配置失败，已降级为空数组: \(String(describing: error))")
                return []
            }
        }
    }

    public func saveProfiles(_ profiles: [LLMProfile]) throws {
        try lock.withLock { _ in
            let data = try JSONEncoder().encode(profiles)
            userDefaults().set(data, forKey: profilesKey)
        }
    }

    public func activeProfileID() -> UUID? {
        lock.withLock { _ in
            guard let raw = userDefaults().string(forKey: activeProfileIDKey) else {
                return nil
            }
            return UUID(uuidString: raw)
        }
    }

    public func setActiveProfileID(_ id: UUID?) {
        lock.withLock { _ in
            let defaults = userDefaults()
            if let id {
                defaults.set(id.uuidString, forKey: activeProfileIDKey)
            } else {
                defaults.removeObject(forKey: activeProfileIDKey)
            }
        }
    }

    public func visionProfileID() -> UUID? {
        lock.withLock { _ in
            guard let raw = userDefaults().string(forKey: visionProfileIDKey) else {
                return nil
            }
            return UUID(uuidString: raw)
        }
    }

    public func setVisionProfileID(_ id: UUID?) {
        lock.withLock { _ in
            let defaults = userDefaults()
            if let id {
                defaults.set(id.uuidString, forKey: visionProfileIDKey)
            } else {
                defaults.removeObject(forKey: visionProfileIDKey)
            }
        }
    }

    private func userDefaults() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }
}
