import Foundation
import Synchronization
import Testing

@testable import NovelCore

private final class TagStubHTTPClient: HTTPClient {
    private let handler: @Sendable (URLRequest) throws -> (Data, Int)
    private let requests = Mutex<[URLRequest]>([])

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
        self.handler = handler
    }

    var lastRequest: URLRequest? { requests.withLock { $0.last } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.withLock { $0.append(request) }
        let (data, status) = try handler(request)
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        return (data, response)
    }
}

struct TagSuggestionTests {
    @Test("解码英文标签补全 Fixture")
    func decodesEnglishSuggestions() async throws {
        let url = try #require(Bundle.module.url(forResource: "suggest_tags_en", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let http = TagStubHTTPClient { _ in (data, 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let suggestions = try await client.suggestTags(prompt: "1g", model: .v45Full, language: .en)
        #expect(suggestions.count == 2)
        #expect(suggestions[0] == TagSuggestion(tag: "1girl", englishTag: "1girl", count: 10000, confidence: 0.99))

        let requestURL = try #require(http.lastRequest?.url)
        let components = try #require(URLComponents(url: requestURL, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.contains(URLQueryItem(name: "lang", value: "en")) == true)
    }

    @Test("解码日文裸数组标签补全 Fixture")
    func decodesJapaneseSuggestions() async throws {
        let url = try #require(Bundle.module.url(forResource: "suggest_tags_jp", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let http = TagStubHTTPClient { _ in (data, 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let suggestions = try await client.suggestTags(prompt: "猫", model: .v45Full, language: .jp)
        #expect(suggestions.count == 2)
        #expect(suggestions[0] == TagSuggestion(tag: "猫耳", englishTag: "cat ears", count: 9850, confidence: nil))
    }

    @Test("空白查询不发网络请求")
    func emptyPromptSkipsRequest() async throws {
        let http = TagStubHTTPClient { _ in (Data(), 200) }
        let client = APIClient(server: .official, token: "pst-test", http: http)

        let suggestions = try await client.suggestTags(prompt: "   ")
        #expect(suggestions.isEmpty)
        #expect(http.lastRequest == nil)
    }
}
