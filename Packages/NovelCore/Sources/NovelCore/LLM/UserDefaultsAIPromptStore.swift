import Foundation
import Synchronization

/// 基于 `UserDefaults` 的全局 AI 指令配置持久化实现（线程安全、容错降级）。
public final class UserDefaultsAIPromptStore: AIPromptStore, Sendable {
    private let suiteName: String?
    private let configurationKey: String
    private let lock = Mutex(())

    public init(
        suiteName: String? = nil,
        keyPrefix: String = "com.incohua.novelnative.aiPrompt"
    ) {
        self.suiteName = suiteName
        self.configurationKey = "\(keyPrefix).configuration"
    }

    public func loadConfiguration() throws -> AIPromptConfiguration {
        lock.withLock { _ in
            guard let data = userDefaults().data(forKey: configurationKey) else {
                return AIPromptConfiguration()
            }
            do {
                return try JSONDecoder().decode(AIPromptConfiguration.self, from: data)
            } catch {
                Log.storage.error("读取全局 AI 指令配置失败，已降级为默认配置: \(String(describing: error))")
                return AIPromptConfiguration()
            }
        }
    }

    public func saveConfiguration(_ configuration: AIPromptConfiguration) throws {
        try lock.withLock { _ in
            let data = try JSONEncoder().encode(configuration)
            userDefaults().set(data, forKey: configurationKey)
        }
    }

    private func userDefaults() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }
}
