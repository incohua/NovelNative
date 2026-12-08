import Foundation

/// 发往多模态 OpenAI 兼容大模型的图像输入载荷（自动嗅探 MIME 构造标准 `data:` URL）。
public struct LLMImageInput: Equatable, Sendable {
    /// OpenAI Vision `image_url.detail` 清晰度档位。
    public enum Detail: String, CaseIterable, Codable, Hashable, Sendable {
        case auto
        case low
        case high
    }

    public let data: Data
    public let mimeType: String
    public let detail: Detail

    public init(data: Data, mimeType: String? = nil, detail: Detail = .auto) {
        self.data = data
        self.mimeType = Self.resolvedMIMEType(explicit: mimeType, data: data)
        self.detail = detail
    }

    /// 校验非空字节并构建规范图像输入载荷。
    public static func validated(
        data: Data,
        mimeType: String? = nil,
        detail: Detail = .auto
    ) throws(LLMError) -> LLMImageInput {
        guard !data.isEmpty else {
            throw .emptyImageData
        }
        return LLMImageInput(data: data, mimeType: mimeType, detail: detail)
    }

    /// 构造标准 Base64 Data URL（避免第三方 SDK 便利方法硬编码 `image/jpeg` 导致 PNG/WebP MIME 错配）。
    public var dataURLString: String {
        "data:\(mimeType);base64,\(data.base64EncodedString())"
    }

    /// 按文件魔数识别 PNG / JPEG / WebP MIME 类型；未知格式安全回退至 `image/jpeg`。
    public static func detectMIMEType(for data: Data) -> String {
        if data.count >= 4 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(data.startIndex, offsetBy: 1)]
            let b2 = data[data.index(data.startIndex, offsetBy: 2)]
            let b3 = data[data.index(data.startIndex, offsetBy: 3)]
            if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 {
                return "image/png"
            }
            if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF {
                return "image/jpeg"
            }
            if data.count >= 12
                && b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46
            {
                let w0 = data[data.index(data.startIndex, offsetBy: 8)]
                let w1 = data[data.index(data.startIndex, offsetBy: 9)]
                let w2 = data[data.index(data.startIndex, offsetBy: 10)]
                let w3 = data[data.index(data.startIndex, offsetBy: 11)]
                if w0 == 0x57 && w1 == 0x45 && w2 == 0x42 && w3 == 0x50 {
                    return "image/webp"
                }
            }
        }
        return "image/jpeg"
    }

    private static func resolvedMIMEType(explicit: String?, data: Data) -> String {
        let trimmed = explicit?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if trimmed.hasPrefix("image/") {
            let subtype = trimmed.dropFirst("image/".count)
            let isValidSubtype =
                !subtype.isEmpty
                && subtype.allSatisfy { ch in
                    ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "+" || ch == "-" || ch == "_")
                }
            if isValidSubtype {
                return trimmed
            }
        }
        return detectMIMEType(for: data)
    }
}
