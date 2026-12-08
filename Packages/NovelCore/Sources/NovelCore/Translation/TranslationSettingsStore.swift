import Foundation

/// 翻译引擎配置的持久化协议（不含密钥）。
public protocol TranslationSettingsStore: Sendable {
    func loadSettings() -> TranslationSettings
    func saveSettings(_ settings: TranslationSettings) throws
}
