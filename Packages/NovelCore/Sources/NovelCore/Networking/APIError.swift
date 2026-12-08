import Foundation

/// 与服务端通信时可能出现的错误。UI 层只根据 case 决定提示文案，不直接展示原始信息。
public enum APIError: Error, Equatable, Sendable {
    /// 没有为当前服务端配置 token。
    case missingToken
    /// token 无效或已过期（HTTP 401）。
    case unauthorized
    /// Anlas 额度或点数不足（HTTP 402）。
    case insufficientCredits(message: String?)
    /// 服务端拒绝访问（HTTP 403），可能是额度、订阅或模型权限限制。
    case forbidden(message: String?)
    /// 请求过于频繁（HTTP 429）。
    case rateLimited
    /// 服务端内部错误（HTTP 5xx）。
    case server(status: Int, message: String?)
    /// 其他非 2xx 状态码。
    case http(status: Int, message: String?)
    /// 响应不是 HTTP 响应，或内容无法解析。
    case invalidResponse
    /// 网络层失败（断网、超时、TLS 等）。
    case transport(URLError.Code)

    /// 按状态码归类。2xx 不应调用此方法。
    static func from(status: Int, body: Data) -> APIError {
        let message = ErrorBody.message(from: body)
        switch status {
        case 401: return .unauthorized
        case 402: return .insufficientCredits(message: message)
        case 403: return .forbidden(message: message)
        case 429: return .rateLimited
        case 500...599: return .server(status: status, message: message)
        default: return .http(status: status, message: message)
        }
    }
}

/// 兼容提取官方 `message` 与常见异构网关返回的 `detail` / `msg` / `error` / `data` 错误文本（含数组型 `detail` 与忽略 `error: false` / 对象型 `data`）。
private enum ErrorBody {
    static func message(from rawData: Data) -> String? {
        guard !rawData.isEmpty,
            let object = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any]
        else {
            return nil
        }
        let orderedKeys = ["message", "detail", "msg", "error", "data"]
        for key in orderedKeys {
            if let text = extractText(from: object[key], allowNestedObject: key != "data") {
                return text
            }
        }
        return nil
    }

    private static func extractText(from value: Any?, allowNestedObject: Bool) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if allowNestedObject, let dict = value as? [String: Any] {
            for nestedKey in ["message", "detail", "msg", "error"] {
                if let nested = extractText(from: dict[nestedKey], allowNestedObject: false) {
                    return nested
                }
            }
        }
        if let array = value as? [Any] {
            for element in array {
                if let extracted = extractText(from: element, allowNestedObject: true) {
                    return extracted
                }
            }
        }
        return nil
    }
}
