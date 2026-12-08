import Foundation

/// 翻译服务专用钥匙串凭证固定标识符（与服务端和 LLM 配置 UUID 隔离）。
public enum TranslationCredential {
    /// 百度翻译开放平台密钥在 `CredentialStore` 中对应的固定 UUID。
    // swift-format-ignore: NeverForceUnwrap
    public static let baiduSecretID = UUID(uuidString: "6E6F7665-6C61-4900-8100-000000000001")!
}
