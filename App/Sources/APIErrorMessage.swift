import Foundation
import NovelCore

/// 将底层错误转换为简短自解释的本地化中文提示，不直接暴露服务端原始英文报错。
enum APIErrorMessage {
    static func message(for error: APIError) -> String {
        switch error {
        case .missingToken:
            return String(localized: "请先配置 API Token")
        case .unauthorized:
            return String(localized: "Token 无效或已过期")
        case .insufficientCredits:
            return String(localized: "余额或点数不足")
        case .forbidden:
            return String(localized: "请求被拒绝，请检查权限或模型限制")
        case .rateLimited:
            return String(localized: "请求过于频繁，请稍后再试")
        case .server(let status, _):
            return String(localized: "服务器异常（\(status)）")
        case .http(let status, _):
            if status == 404 || status == 405 {
                return String(localized: "接口路径不存在，请检查服务器地址")
            }
            if status == 422 {
                return String(localized: "参数不被当前服务端支持（422）")
            }
            if status == 501 {
                return String(localized: "当前服务协议不支持该工具")
            }
            return String(localized: "请求失败（\(status)）")
        case .invalidResponse:
            return String(localized: "响应格式无法识别")
        case .transport(let code):
            if code == .timedOut {
                return String(localized: "请求超时，可在设置中调大超时时间")
            }
            return String(localized: "网络连接失败")
        }
    }

    static func message(for error: ServerProfileError) -> String {
        switch error {
        case .emptyName:
            return String(localized: "请输入服务器名称")
        case .invalidURL:
            return String(localized: "请输入合法的接口基础地址")
        case .insecureScheme:
            return String(localized: "仅支持 HTTPS 地址")
        }
    }

    static func message(for error: CooccurrenceDataPackError) -> String {
        switch error {
        case .networkFailed:
            return String(localized: "下载失败，请检查网络")
        case .downloadInterrupted:
            return String(localized: "下载中断，请重试")
        case .httpFailed(let statusCode):
            return String(localized: "下载失败（\(statusCode)）")
        case .checksumMismatch:
            return String(localized: "数据包校验失败")
        case .corruptedGzip:
            return String(localized: "数据包解压失败")
        case .corruptedDatabase:
            return String(localized: "词库文件损坏")
        case .installationFailed:
            return String(localized: "安装词库失败")
        case .cancelled:
            return String(localized: "已取消下载")
        case .ioFailed:
            return String(localized: "无法写入本地存储")
        }
    }

    static func message(forLLMError error: LLMError) -> String {
        switch error {
        case .emptyName:
            return String(localized: "请输入配置名称")
        case .invalidBaseURL:
            return String(localized: "请输入合法的 OpenAI 兼容接口地址")
        case .insecureScheme:
            return String(localized: "仅支持 HTTPS 地址")
        case .missingAPIKey:
            return String(localized: "请先填写 API Key")
        case .missingModel:
            return String(localized: "请先选择或填写模型 ID")
        case .emptyPrompt:
            return String(localized: "请先输入提示词内容")
        case .emptyPresetName:
            return String(localized: "请输入预设名称")
        case .emptySystemPrompt:
            return String(localized: "请输入系统指令内容")
        case .emptyInstruction:
            return String(localized: "请输入修改指令")
        case .emptyImageData:
            return String(localized: "无法读取图片内容")
        case .visionNotSupported:
            return String(localized: "当前模型不支持图片识别，请切换多模态模型")
        case .unauthorized:
            return String(localized: "API Key 无效或无权访问")
        case .rateLimited:
            return String(localized: "请求过于频繁，请稍后再试")
        case .invalidResponse:
            return String(localized: "模型返回内容无法解析")
        case .requestFailed(let statusCode):
            if let statusCode {
                return String(localized: "模型请求失败（\(statusCode)）")
            }
            return String(localized: "模型服务连接失败")
        case .cancelled:
            return String(localized: "已取消")
        }
    }

    static func message(forTranslationError error: TranslationError) -> String {
        switch error {
        case .emptyText:
            return String(localized: "请输入需要翻译的中文")
        case .unavailable:
            return String(localized: "当前引擎不可用")
        case .missingCredentials:
            return String(localized: "请先在设置中补全凭证或模型配置")
        case .unauthorized:
            return String(localized: "凭证校验失败，请检查密钥")
        case .rateLimited:
            return String(localized: "翻译请求过于频繁，请稍后再试")
        case .invalidResponse:
            return String(localized: "翻译响应格式无法识别")
        case .timedOut:
            return String(localized: "翻译请求超时")
        case .requestFailed(let statusCode):
            if let statusCode {
                return String(localized: "翻译失败（\(statusCode)）")
            }
            return String(localized: "翻译网络连接失败")
        case .cancelled:
            return String(localized: "已取消")
        }
    }
}
