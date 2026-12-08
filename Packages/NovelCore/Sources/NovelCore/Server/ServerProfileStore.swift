import Foundation

/// 读写用户配置的第三方服务端列表与当前选中的服务端。
public protocol ServerProfileStore: Sendable {
    /// 读取用户添加的自定义服务端（不含内置官方服务）。
    func customProfiles() throws -> [ServerProfile]

    /// 覆盖保存自定义服务端列表。
    func saveCustomProfiles(_ profiles: [ServerProfile]) throws

    /// 读取当前选中的服务端 ID；未设置时返回 `ServerProfile.official.id`。
    func selectedServerID() -> UUID

    /// 保存当前选中的服务端 ID。
    func setSelectedServerID(_ id: UUID)
}

extension ServerProfileStore {
    /// 返回完整服务端列表，官方服务固定排在第一位。
    public func allProfiles() throws -> [ServerProfile] {
        let custom = try customProfiles().filter { $0.id != ServerProfile.official.id }
        return [.official] + custom
    }

    /// 返回当前选中的服务端，若已不存在则回退到官方服务。
    public func activeProfile() throws -> ServerProfile {
        let selected = selectedServerID()
        let profiles = try allProfiles()
        return profiles.first { $0.id == selected } ?? .official
    }
}
