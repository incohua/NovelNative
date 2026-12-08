import Foundation
import Synchronization

/// 基于 `UserDefaults` 的翻译引擎配置持久化实现（不保存任何密钥）。
public final class UserDefaultsTranslationSettingsStore: TranslationSettingsStore, Sendable {
    private let suiteName: String?
    private let settingsKey: String
    private let lock = Mutex(())

    public init(
        suiteName: String? = nil,
        key: String = "com.incohua.novelnative.translation.settings"
    ) {
        self.suiteName = suiteName
        self.settingsKey = key
    }

    public func loadSettings() -> TranslationSettings {
        lock.withLock { _ in
            guard let data = userDefaults().data(forKey: settingsKey) else {
                return TranslationSettings()
            }
            do {
                return try JSONDecoder().decode(TranslationSettings.self, from: data)
            } catch {
                Log.storage.error("读取翻译配置失败，已回退默认值")
                return TranslationSettings()
            }
        }
    }

    public func saveSettings(_ settings: TranslationSettings) throws {
        try lock.withLock { _ in
            let data = try JSONEncoder().encode(settings)
            userDefaults().set(data, forKey: settingsKey)
        }
    }

    private func userDefaults() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }
}
