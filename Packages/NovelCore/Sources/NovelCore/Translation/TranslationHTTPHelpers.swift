import Foundation

/// 翻译引擎共用的 HTTP 请求执行与错误映射辅助，统一收拢传输错误与非 2xx 状态码处理。
enum TranslationHTTPHelpers {
    /// 执行翻译 HTTP 请求并将取消、超时与网络传输异常映射为 `TranslationError`。
    static func performRequest(
        _ request: URLRequest,
        via http: any HTTPClient
    ) async throws(TranslationError) -> (Data, HTTPURLResponse) {
        do {
            return try await http.data(for: request)
        } catch is CancellationError {
            throw .cancelled
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw .cancelled
            case .timedOut:
                throw .timedOut
            default:
                throw .requestFailed(statusCode: nil)
            }
        } catch {
            throw .requestFailed(statusCode: nil)
        }
    }

    /// 校验翻译 HTTP 响应状态码，并在非 2xx 时按各引擎约定映射为 `TranslationError`。
    static func validateHTTPStatus(
        _ statusCode: Int,
        engineName: String,
        mapsUnauthorized: Bool = false,
        mapsRateLimit: Bool = false,
        logRateLimit: Bool = false,
        onUnauthorized: (() -> Void)? = nil
    ) throws(TranslationError) {
        if (200..<300).contains(statusCode) {
            return
        }
        if mapsUnauthorized && (statusCode == 401 || statusCode == 403) {
            onUnauthorized?()
            throw .unauthorized
        }
        if mapsRateLimit && statusCode == 429 {
            if logRateLimit {
                Log.network.notice("\(engineName, privacy: .public)返回非 2xx 状态码: \(statusCode, privacy: .public)")
            }
            throw .rateLimited
        }
        Log.network.notice("\(engineName, privacy: .public)返回非 2xx 状态码: \(statusCode, privacy: .public)")
        throw .requestFailed(statusCode: statusCode)
    }
}
