import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct FeedbackURLBuilderTests {
    @Test("Bug 报告链接包含完整预填字段并正确编码特殊字符")
    func bugReportURLIncludesExpectedQueryParameters() throws {
        let environment = FeedbackURLBuilder.Environment(
            appVersion: "0.1.0 (1)",
            iosVersion: "26.2",
            deviceIdentifier: "iPhone17,1",
            channel: .altStoreSideStore,
            endpointType: .customNovelAI
        )

        let url = FeedbackURLBuilder.bugReportURL(environment: environment)
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "github.com")
        #expect(components.path == "/incohua/novelnative/issues/new")

        let queryMap = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") }
        )
        #expect(queryMap["template"] == "bug_report.yml")
        #expect(queryMap["app-version"] == "0.1.0 (1)")
        #expect(queryMap["ios-version"] == "26.2")
        #expect(queryMap["device"] == "iPhone17,1")
        #expect(queryMap["channel"] == "AltStore / SideStore")
        #expect(queryMap["endpoint-type"] == "Custom (NovelAI-compatible)")
        #expect(url.absoluteString.contains("AltStore%20/%20SideStore"))
    }

    @Test("功能建议链接指向 feature_request.yml 模板且不附带多余敏感字段")
    func featureRequestURLUsesFeatureTemplate() throws {
        let url = FeedbackURLBuilder.featureRequestURL()
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path == "/incohua/novelnative/issues/new")
        #expect(components.queryItems == [URLQueryItem(name: "template", value: "feature_request.yml")])
    }

    @Test("按服务端配置映射粗粒度 endpoint-type，绝不泄露自定义域名、节点名或 Token")
    func endpointTypeMappingNeverLeaksSensitiveServerInfo() throws {
        let officialURL = FeedbackURLBuilder.bugReportURL(for: .official)
        let officialItems = try #require(URLComponents(url: officialURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(officialItems.contains(URLQueryItem(name: "endpoint-type", value: "Official NovelAI")))

        let customNovelAI = try ServerProfile.custom(
            name: "PrivateSecretRelayName",
            baseURLString: "https://secret-relay.internal.example/novelai",
            apiStyle: .novelAI
        )
        let customNovelAIURL = FeedbackURLBuilder.bugReportURL(for: customNovelAI)
        let customNovelAIString = customNovelAIURL.absoluteString
        #expect(
            try #require(URLComponents(url: customNovelAIURL, resolvingAgainstBaseURL: false)?.queryItems)
                .contains(URLQueryItem(name: "endpoint-type", value: "Custom (NovelAI-compatible)"))
        )
        #expect(!customNovelAIString.localizedStandardContains("secret-relay"))
        #expect(!customNovelAIString.localizedStandardContains("PrivateSecretRelayName"))
        #expect(!customNovelAIString.localizedStandardContains("pst-"))

        let customOpenAI = try ServerProfile.custom(
            name: "MyOpenAIRelay",
            baseURLString: "https://openai-proxy.internal.example/v1",
            apiStyle: .openAIImages
        )
        let customOpenAIURL = FeedbackURLBuilder.bugReportURL(for: customOpenAI)
        let customOpenAIString = customOpenAIURL.absoluteString
        #expect(
            try #require(URLComponents(url: customOpenAIURL, resolvingAgainstBaseURL: false)?.queryItems)
                .contains(URLQueryItem(name: "endpoint-type", value: "Custom (OpenAI Images)"))
        )
        #expect(!customOpenAIString.localizedStandardContains("openai-proxy"))
        #expect(!customOpenAIString.localizedStandardContains("MyOpenAIRelay"))
    }
}
