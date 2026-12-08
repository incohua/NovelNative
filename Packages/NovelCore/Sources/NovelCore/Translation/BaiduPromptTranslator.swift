import CryptoKit
import Foundation

/// 基于百度翻译开放平台的快速中译英引擎（`CryptoKit.Insecure.MD5` 签名，密钥仅从 `CredentialStore` 读取）。
public struct BaiduPromptTranslator: PromptTranslationEngine, Sendable {
    private struct BaiduResponse: Decodable {
        struct Entry: Decodable {
            let src: String?
            let dst: String
        }

        let errorCode: String?
        let transResult: [Entry]?

        enum CodingKeys: String, CodingKey {
            case errorCode = "error_code"
            case transResult = "trans_result"
        }
    }

    public let kind: TranslationEngineKind = .baidu

    private let http: any HTTPClient
    private let settingsStore: any TranslationSettingsStore
    private let credentials: any CredentialStore
    private let timeoutInterval: TimeInterval
    private let saltProvider: @Sendable () -> String

    public init(
        http: any HTTPClient,
        settingsStore: any TranslationSettingsStore,
        credentials: any CredentialStore,
        timeoutInterval: TimeInterval = 5,
        saltProvider: @escaping @Sendable () -> String = { String(Int.random(in: 100_000...999_999_999)) }
    ) {
        self.http = http
        self.settingsStore = settingsStore
        self.credentials = credentials
        self.timeoutInterval = timeoutInterval
        self.saltProvider = saltProvider
    }

    public func translateChineseToEnglish(_ text: String) async throws(TranslationError) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw .emptyText
        }

        let appID = settingsStore.loadSettings().baiduAppID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretKey =
            (try? credentials.token(for: TranslationCredential.baiduSecretID))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !appID.isEmpty, !secretKey.isEmpty else {
            throw .missingCredentials
        }

        let salt = saltProvider()
        let sign = Self.makeSignature(appID: appID, query: trimmed, salt: salt, secretKey: secretKey)

        guard let url = URL(string: "https://fanyi-api.baidu.com/api/trans/vip/translate") else {
            throw .invalidResponse
        }

        var formComponents = URLComponents()
        formComponents.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "from", value: "zh"),
            URLQueryItem(name: "to", value: "en"),
            URLQueryItem(name: "appid", value: appID),
            URLQueryItem(name: "salt", value: salt),
            URLQueryItem(name: "sign", value: sign),
        ]
        let formBody = formComponents.percentEncodedQuery ?? ""

        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
        request.httpMethod = "POST"
        request.httpBody = Data(formBody.utf8)
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")

        let (data, response) = try await TranslationHTTPHelpers.performRequest(request, via: http)
        try TranslationHTTPHelpers.validateHTTPStatus(
            response.statusCode,
            engineName: "百度翻译"
        )

        let decoded: BaiduResponse
        do {
            decoded = try JSONDecoder().decode(BaiduResponse.self, from: data)
        } catch {
            throw .invalidResponse
        }

        if let errorCode = decoded.errorCode, !errorCode.isEmpty, errorCode != "52000" {
            Log.network.notice("百度翻译返回错误码: \(errorCode, privacy: .public)")
            switch errorCode {
            case "52003", "54001":
                throw .unauthorized
            case "54003", "54005", "54004":
                throw .rateLimited
            default:
                throw .requestFailed(statusCode: nil)
            }
        }

        let joined = (decoded.transResult ?? [])
            .map { $0.dst.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
        guard !joined.isEmpty else {
            throw .invalidResponse
        }
        return joined
    }

    /// 按百度翻译规范计算 `MD5(appid + q + salt + secretKey)` 的 32 位小写十六进制签名。
    public static func makeSignature(
        appID: String,
        query: String,
        salt: String,
        secretKey: String
    ) -> String {
        let digest = Insecure.MD5.hash(data: Data("\(appID)\(query)\(salt)\(secretKey)".utf8))
        let hexDigits: [Character] = [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
        ]
        var result = ""
        result.reserveCapacity(32)
        for byte in digest {
            result.append(hexDigits[Int(byte >> 4)])
            result.append(hexDigits[Int(byte & 0x0F)])
        }
        return result
    }
}
