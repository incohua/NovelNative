import Foundation
import Synchronization

/// 预览与测试用的纯内存翻译配置存储。
public final class InMemoryTranslationSettingsStore: TranslationSettingsStore, Sendable {
    private let state: Mutex<TranslationSettings>

    public init(settings: TranslationSettings = TranslationSettings()) {
        self.state = Mutex(settings)
    }

    public func loadSettings() -> TranslationSettings {
        state.withLock { $0 }
    }

    public func saveSettings(_ settings: TranslationSettings) throws {
        state.withLock { $0 = settings }
    }
}
