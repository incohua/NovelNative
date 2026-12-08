import Foundation
import Security

/// 把 token 存进钥匙串（generic password），account 为服务端 id。
///
/// 只在本机设备可用，不随 iCloud 钥匙串同步，也不进入设备备份。
public struct KeychainCredentialStore: CredentialStore {
    /// 钥匙串条目的 service 名。发布后不能改，否则已保存的 token 全部找不到。
    public static let defaultService = "com.incohua.novelnative.token"

    private let service: String

    public init(service: String = defaultService) {
        self.service = service
    }

    public func token(for serverID: UUID) throws(CredentialStoreError) -> String? {
        var query = baseQuery(for: serverID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data, let token = String(data: data, encoding: .utf8) else {
                throw .invalidData
            }
            return token
        case errSecItemNotFound:
            return nil
        default:
            Log.storage.error("读取钥匙串失败: \(status)")
            throw .keychain(status: status)
        }
    }

    public func setToken(_ token: String?, for serverID: UUID) throws(CredentialStoreError) {
        let query = baseQuery(for: serverID)
        guard let token else {
            let deleteStatus = SecItemDelete(query as CFDictionary)
            guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
                Log.storage.error("删除钥匙串条目失败: \(deleteStatus)")
                throw .keychain(status: deleteStatus)
            }
            return
        }

        let payload = Data(token.utf8)
        let updateFields: [String: Any] = [
            kSecValueData as String: payload,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateFields as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            Log.storage.error("更新钥匙串失败: \(updateStatus)")
            throw .keychain(status: updateStatus)
        }

        var attributes = query
        attributes[kSecValueData as String] = payload
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(attributes as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            Log.storage.error("写入钥匙串失败: \(addStatus)")
            throw .keychain(status: addStatus)
        }
    }

    private func baseQuery(for serverID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverID.uuidString,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }
}
