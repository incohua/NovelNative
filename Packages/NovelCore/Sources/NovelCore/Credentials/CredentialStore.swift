import Foundation

/// 按服务端保存 token。生产环境用钥匙串，测试和预览用内存实现。
public protocol CredentialStore: Sendable {
    func token(for serverID: UUID) throws(CredentialStoreError) -> String?
    /// 传入 nil 表示删除。
    func setToken(_ token: String?, for serverID: UUID) throws(CredentialStoreError)
}
