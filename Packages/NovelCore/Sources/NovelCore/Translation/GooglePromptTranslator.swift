import Foundation

/// 基于 Google 轻量翻译接口（`translate.googleapis.com`）的快速中译英引擎。
public struct GooglePromptTranslator: PromptTranslationEngine, Sendable {
    public let kind: TranslationEngineKind = .google

    private let http: any HTTPClient
    private let timeoutInterval: TimeInterval

    public init(http: any HTTPClient, timeoutInterval: TimeInterval = 5) {
        self.http = http
        self.timeoutInterval = timeoutInterval
    }

    public func translateChineseToEnglish(_ text: String) async throws(TranslationError) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .emptyText
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "translate.googleapis.com"
        components.path = "/translate_a/single"
        components.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: "zh-CN"),
            URLQueryItem(name: "tl", value: "en"),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: trimmed),
        ]
        guard let url = components.url else {
            throw .invalidResponse
        }

        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await TranslationHTTPHelpers.performRequest(request, via: http)
        try TranslationHTTPHelpers.validateHTTPStatus(
            response.statusCode,
            engineName: "Google 翻译",
            mapsRateLimit: true,
            logRateLimit: true
        )

        guard let parsed = Self.parseTranslationPayload(data), !parsed.isEmpty else {
            throw .invalidResponse
        }
        return parsed
    }

    /// 解析 `translate_a/single` 返回的嵌套 JSON 数组，拼接所有译文分片。
    public static func parseTranslationPayload(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
            let sentences = root.first as? [Any]
        else {
            return nil
        }

        var fragments: [String] = []
        for entry in sentences {
            if let tuple = entry as? [Any], let translated = tuple.first as? String {
                let piece = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty {
                    fragments.append(piece)
                }
            }
        }
        guard !fragments.isEmpty else { return nil }
        return fragments.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}
