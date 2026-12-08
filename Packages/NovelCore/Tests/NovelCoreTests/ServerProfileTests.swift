import Foundation
import Testing

@testable import NovelCore

struct ServerProfileTests {
    @Test("官方服务地址固定")
    func officialProfile() {
        #expect(ServerProfile.official.baseURL.absoluteString == "https://image.novelai.net")
        #expect(ServerProfile.official.kind == .official)
    }

    @Test("第三方地址去掉首尾空白和末尾斜杠")
    func normalizesCustomURL() throws {
        let profile = try ServerProfile.custom(name: " 中转 ", baseURLString: "  https://relay.example.com/novelai/ \n")
        #expect(profile.name == "中转")
        #expect(profile.baseURL.absoluteString == "https://relay.example.com/novelai")
        #expect(profile.kind == .custom)
    }

    @Test("拼接口地址时保留路径前缀")
    func endpointKeepsPathPrefix() throws {
        let profile = try ServerProfile.custom(name: "中转", baseURLString: "https://relay.example.com/novelai")
        #expect(
            profile.endpoint("ai/generate-image").absoluteString
                == "https://relay.example.com/novelai/ai/generate-image"
        )
    }

    @Test("第三方地址自动剥离误填的生图尾路径并保留路由前缀")
    func stripsRedundantGenerateSuffix() throws {
        let profile = try ServerProfile.custom(
            name: "中转",
            baseURLString: "https://relay.example.com/novelai/ai/generate-image/"
        )
        #expect(profile.baseURL.absoluteString == "https://relay.example.com/novelai")
        #expect(
            profile.endpoint("ai/generate-image").absoluteString
                == "https://relay.example.com/novelai/ai/generate-image"
        )
    }

    @Test(
        "拒绝不合法的第三方地址",
        arguments: [
            ("http://relay.example.com", ServerProfileError.insecureScheme),
            ("relay.example.com", .invalidURL),
            ("https://", .invalidURL),
            ("https://relay.example.com?key=1", .invalidURL),
            ("https://relay.example.com/std/image.html", .invalidURL),
            ("", .invalidURL),
        ]
    )
    func rejectsInvalidURL(input: String, expected: ServerProfileError) {
        #expect(throws: expected) {
            try ServerProfile.custom(name: "中转", baseURLString: input)
        }
    }

    @Test("名称不能为空")
    func rejectsEmptyName() {
        #expect(throws: ServerProfileError.emptyName) {
            try ServerProfile.custom(name: "  ", baseURLString: "https://relay.example.com")
        }
    }
}
