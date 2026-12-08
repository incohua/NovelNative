import Foundation
import Testing

@testable import NovelCore

struct ServerProfileStoreTests {
    @Test("内存存储始终把官方服务排在首位且过滤重复官方 ID")
    func inMemoryStoreProtectsOfficialProfile() throws {
        let custom = try ServerProfile.custom(name: "中转节点", baseURLString: "https://relay.example.com/nai")
        let duplicateOfficial = ServerProfile(
            id: ServerProfile.official.id,
            name: "冒充官方",
            baseURL: ServerProfile.official.baseURL,
            kind: .custom
        )

        let store = InMemoryServerProfileStore()
        try store.saveCustomProfiles([duplicateOfficial, custom])

        let all = try store.allProfiles()
        #expect(all.count == 2)
        #expect(all[0] == .official)
        #expect(all[1] == custom)
        #expect(try store.activeProfile() == .official)

        store.setSelectedServerID(custom.id)
        #expect(try store.activeProfile() == custom)

        // 删除当前选中服务端后自动回退到官方服务
        try store.saveCustomProfiles([])
        #expect(try store.activeProfile() == .official)
    }

    @Test("UserDefaults 存储能持久化自定义服务端和选中 ID")
    func userDefaultsStorePersistsProfiles() throws {
        let suiteName = "NovelCoreTests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let custom = try ServerProfile.custom(name: "自建中转", baseURLString: "https://relay.example.com/v1")
        let writer = UserDefaultsServerProfileStore(suiteName: suiteName)
        try writer.saveCustomProfiles([custom])
        writer.setSelectedServerID(custom.id)

        let reader = UserDefaultsServerProfileStore(suiteName: suiteName)
        let loaded = try reader.customProfiles()
        #expect(loaded == [custom])
        #expect(reader.selectedServerID() == custom.id)
        #expect(try reader.activeProfile() == custom)
    }

    @Test("UserDefaultsServerProfileStore 逐条容错跳过损坏服务端记录，不锁死后续保存")
    func userDefaultsStoreSkipsCorruptedElement() throws {
        let suiteName = "NovelCoreTests.Lossy.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let healthy = try ServerProfile.custom(name: "健康节点", baseURLString: "https://relay.example.com/nai")
        let healthyJSON = try String(decoding: JSONEncoder().encode(healthy), as: UTF8.self)
        let mixedPayload = Data("[\(healthyJSON), {\"id\":\"not-a-uuid\",\"name\":123}]".utf8)
        defaults.set(mixedPayload, forKey: "com.incohua.novelnative.servers.custom")

        let store = UserDefaultsServerProfileStore(suiteName: suiteName)
        let loaded = try store.customProfiles()
        #expect(loaded == [healthy])

        // 即使整个 JSON 彻底损坏，也降级为空并允许继续写入新配置
        defaults.set(Data("{broken".utf8), forKey: "com.incohua.novelnative.servers.custom")
        #expect(try store.customProfiles().isEmpty)
        try store.saveCustomProfiles([healthy])
        #expect(try store.customProfiles() == [healthy])
    }
}
