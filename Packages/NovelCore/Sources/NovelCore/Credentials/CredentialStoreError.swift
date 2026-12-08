/// 读写 token 时的错误。
public enum CredentialStoreError: Error, Equatable, Sendable {
    /// 钥匙串返回的 OSStatus。
    case keychain(status: Int32)
    case invalidData
}
