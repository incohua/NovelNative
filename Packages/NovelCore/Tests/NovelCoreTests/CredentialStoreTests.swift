import Foundation
import Testing

@testable import NovelCore

struct CredentialStoreTests {
    @Test("内存实现按服务端分别保存和删除")
    func inMemoryStore() throws {
        let store = InMemoryCredentialStore()
        let other = UUID()

        try store.setToken("pst-a", for: ServerProfile.official.id)
        try store.setToken("pst-b", for: other)
        #expect(try store.token(for: ServerProfile.official.id) == "pst-a")
        #expect(try store.token(for: other) == "pst-b")

        try store.setToken(nil, for: other)
        #expect(try store.token(for: other) == nil)
    }
}
