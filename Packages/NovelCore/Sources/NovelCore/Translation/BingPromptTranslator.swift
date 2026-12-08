import Foundation
import Synchronization

/// 基于微软 Edge / Bing 轻量翻译端点的快速中译英引擎（含短生命周期认证 Token 内存缓存与 401 自动续期）。
public final class BingPromptTranslator: PromptTranslationEngine, Sendable {
    private struct CachedToken: Sendable {
        var token: String
        var expiresAt: Date
    }

    private struct RequestItem: Encodable {
        let text: String

        enum CodingKeys: String, CodingKey {
            case text = "Text"
        }
    }

    private struct ResponseItem: Decodable {
        struct Translation: Decodable {
            let text: String
        }

        let translations: [Translation]
    }

    public let kind: TranslationEngineKind = .bing

    private let http: any HTTPClient
    private let timeoutInterval: TimeInterval
    private let tokenTTLSeconds: TimeInterval
    private let cachedToken = Mutex<CachedToken?>(nil)

    public init(
        http: any HTTPClient,
        timeoutInterval: TimeInterval = 5,
        tokenTTLSeconds: TimeInterval = 480
    ) {
        self.http = http
        self.timeoutInterval = timeoutInterval
        self.tokenTTLSeconds = tokenTTLSeconds
    }

    public func translateChineseToEnglish(_ text: String) async throws(TranslationError) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .emptyText
        }

        let initialToken = try await validAuthToken(forceRefresh: false)
        do {
            return try await performTranslate(trimmed, bearerToken: initialToken)
        } catch TranslationError.unauthorized {
            let refreshedToken = try await validAuthToken(forceRefresh: true)
            return try await performTranslate(trimmed, bearerToken: refreshedToken)
        }
    }

    private func validAuthToken(forceRefresh: Bool) async throws(TranslationError) -> String {
        if !forceRefresh {
            let existing = cachedToken.withLock { cached -> String? in
                guard let cached, cached.expiresAt > Date.now else { return nil }
                return cached.token
            }
            if let existing {
                return existing
            }
        }

        guard let authURL = URL(string: "https://edge.microsoft.com/translate/auth") else {
            throw .invalidResponse
        }
        var request = URLRequest(url: authURL, timeoutInterval: timeoutInterval)
        request.httpMethod = "GET"

        let (data, response) = try await TranslationHTTPHelpers.performRequest(request, via: http)

        guard (200..<300).contains(response.statusCode),
            let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !token.isEmpty
        else {
            Log.network.notice("Bing 翻译获取临时令牌失败，状态码: \(response.statusCode, privacy: .public)")
            throw .requestFailed(statusCode: response.statusCode)
        }

        let expiresAt = Date.now.addingTimeInterval(tokenTTLSeconds)
        cachedToken.withLock { $0 = CachedToken(token: token, expiresAt: expiresAt) }
        return token
    }

    private func performTranslate(_ text: String, bearerToken: String) async throws(TranslationError) -> String {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api-edge.cognitive.microsofttranslator.com"
        components.path = "/translate"
        components.queryItems = [
            URLQueryItem(name: "from", value: "zh-Hans"),
            URLQueryItem(name: "to", value: "en"),
            URLQueryItem(name: "api-version", value: "3.0"),
        ]
        guard let url = components.url else {
            throw .invalidResponse
        }

        let payload: Data
        do {
            payload = try JSONEncoder().encode([RequestItem(text: text)])
        } catch {
            throw .invalidResponse
        }

        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = "POST"
        request.httpBody = payload
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await TranslationHTTPHelpers.performRequest(request, via: http)
        try TranslationHTTPHelpers.validateHTTPStatus(
            response.statusCode,
            engineName: "Bing 翻译",
            mapsUnauthorized: true,
            mapsRateLimit: true,
            onUnauthorized: { self.cachedToken.withLock { $0 = nil } }
        )

        guard let parsed = Self.parseTranslationPayload(data), !parsed.isEmpty else {
            throw .invalidResponse
        }
        return parsed
    }

    /// 解析 Bing Translator v3 响应 JSON。
    public static func parseTranslationPayload(_ data: Data) -> String? {
        guard let items = try? JSONDecoder().decode([ResponseItem].self, from: data),
            let first = items.first?.translations.first?.text
        else {
            return nil
        }
        let cleaned = first.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cleaned.isEmpty ? nil : cleaned
    }
}
