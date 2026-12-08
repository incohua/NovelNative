import Foundation

/// 翻译引擎选择模式：自动按默认优先级降级，或手动指定首选引擎。
public enum TranslationSelectionMode: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case automatic
    case manual

    public var id: String { rawValue }
}

/// 多引擎中译英偏好配置（不含任何密钥；百度密钥与 LLM API Key 一律存于 `CredentialStore`）。
public struct TranslationSettings: Codable, Equatable, Sendable {
    public var selectionMode: TranslationSelectionMode
    public var preferredEngine: TranslationEngineKind
    public var autoFallback: Bool
    public var baiduAppID: String

    private enum CodingKeys: String, CodingKey {
        case selectionMode
        case preferredEngine
        case autoFallback
        case baiduAppID
    }

    public init(
        selectionMode: TranslationSelectionMode? = nil,
        preferredEngine: TranslationEngineKind = .apple,
        autoFallback: Bool = true,
        baiduAppID: String = ""
    ) {
        self.selectionMode =
            selectionMode
            ?? Self.inferredSelectionMode(preferredEngine: preferredEngine, autoFallback: autoFallback)
        self.preferredEngine = preferredEngine
        self.autoFallback = autoFallback
        self.baiduAppID = baiduAppID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let preferredEngine =
            try container.decodeIfPresent(TranslationEngineKind.self, forKey: .preferredEngine) ?? .apple
        let autoFallback = try container.decodeIfPresent(Bool.self, forKey: .autoFallback) ?? true
        let baiduAppID = try container.decodeIfPresent(String.self, forKey: .baiduAppID) ?? ""
        let selectionMode =
            try container.decodeIfPresent(TranslationSelectionMode.self, forKey: .selectionMode)
            ?? Self.inferredSelectionMode(preferredEngine: preferredEngine, autoFallback: autoFallback)

        self.selectionMode = selectionMode
        self.preferredEngine = preferredEngine
        self.autoFallback = autoFallback
        self.baiduAppID = baiduAppID
    }

    private static func inferredSelectionMode(
        preferredEngine: TranslationEngineKind,
        autoFallback: Bool
    ) -> TranslationSelectionMode {
        if preferredEngine == .apple && autoFallback {
            return .automatic
        }
        return .manual
    }
}
