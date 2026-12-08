import Foundation

/// 自动识别并解包服务端返回的图片负载（支持 ZIP 归档、JSON Base64 数组、裸图片字节及外链 URL JSON）。
public enum ImagePayloadDecoder {
    private static let zipMagic: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private static let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let jpegMagic: [UInt8] = [0xFF, 0xD8, 0xFF]
    private static let riffMagic: [UInt8] = [0x52, 0x49, 0x46, 0x46]
    private static let webpMagic: [UInt8] = [0x57, 0x45, 0x42, 0x50]

    /// 将 `/ai/generate-image`、`/ai/augment-image` 或 `/ai/upscale` 的内联响应体解码为图片数组。
    public static func decodeImages(from data: Data) throws(APIError) -> [GeneratedImage] {
        guard !data.isEmpty else {
            throw .invalidResponse
        }

        if startsWith(data, magic: zipMagic) {
            return try decodeZipImages(from: data)
        }

        if let firstNonWhitespace = firstNonWhitespaceByte(in: data),
            firstNonWhitespace == UInt8(ascii: "{")
        {
            return try decodeJSONImages(from: data)
        }

        if let format = detectImageFormat(in: data) {
            return [GeneratedImage(data: data, index: 0, seed: nil, format: format)]
        }

        throw .invalidResponse
    }

    /// 根据文件魔数判断图片格式，支持 PNG / WebP / JPEG。
    public static func detectImageFormat(in data: Data) -> ImageOutputFormat? {
        if startsWith(data, magic: pngMagic) {
            return .png
        }
        if startsWith(data, magic: jpegMagic) {
            return .jpeg
        }
        if data.count >= 12,
            startsWith(data, magic: riffMagic),
            matches(data, atOffset: 8, magic: webpMagic)
        {
            return .webp
        }
        return nil
    }

    /// 当服务端返回的是包含 HTTPS 图片外链的 JSON（如 `{"data": [{"url": "https://..."}]}` 或单对象 `{"data":{"url":"..."}}`）时提取链接列表。
    static func extractRemoteImageURLs(from data: Data) -> [URL]? {
        guard let first = firstNonWhitespaceByte(in: data),
            first == UInt8(ascii: "{"),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        var urlStrings: [String] = []
        if let dataArray = root["data"] as? [[String: Any]] {
            for item in dataArray {
                if let url = item["url"] as? String, !url.isEmpty {
                    urlStrings.append(url)
                }
            }
        } else if let dataObject = root["data"] as? [String: Any] {
            if let url = dataObject["url"] as? String, !url.isEmpty {
                urlStrings.append(url)
            }
        }
        if urlStrings.isEmpty, let topURL = root["url"] as? String, !topURL.isEmpty {
            urlStrings.append(topURL)
        }
        if urlStrings.isEmpty,
            let nested = root["original_response"] as? [String: Any],
            let nestedURL = nested["url"] as? String,
            !nestedURL.isEmpty
        {
            urlStrings.append(nestedURL)
        }

        let validURLs = urlStrings.compactMap { raw -> URL? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: trimmed), Self.isSafeRemoteImageURL(url) else {
                return nil
            }
            return url
        }
        let bounded = Array(validURLs.prefix(maxRemoteImageCount))
        return bounded.isEmpty ? nil : bounded
    }

    /// 每次生图响应允许提取并拉取的最大外链图像数量，防止恶意中转返回海量外链。
    static let maxRemoteImageCount = 8

    /// 校验外链 URL：仅允许无内嵌凭据、非回环与非私有内网地址的 HTTPS 链接，防 SSRF。
    public static func isSafeRemoteImageURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.user == nil,
            components.password == nil,
            let rawHost = components.host?.lowercased(),
            !rawHost.isEmpty
        else {
            return false
        }
        return !isPrivateOrLoopbackHost(rawHost)
    }

    private static func isPrivateOrLoopbackHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host.hasSuffix(".local")
            || host.hasSuffix(".internal")
            || host == "::1"
            || host == "::"
            || host == "0:0:0:0:0:0:0:1"
            || host == "0:0:0:0:0:0:0:0"
        {
            return true
        }
        // IPv6 链路本地、唯一本地与 IPv4 映射地址
        if host.contains(":") {
            let lower = host.lowercased()
            if lower.hasPrefix("fe8")
                || lower.hasPrefix("fe9")
                || lower.hasPrefix("fea")
                || lower.hasPrefix("feb")
                || lower.hasPrefix("fc")
                || lower.hasPrefix("fd")
                || lower.hasPrefix("::ffff:")
            {
                return true
            }
        }
        // IPv4 字面量检查（RFC1918 / 回环 / 链路本地 / CGNAT / 0.0.0.0/8）
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        if octets.count == 4 {
            let (a, b) = (octets[0], octets[1])
            if a == 0 || a == 10 || a == 127 {
                return true
            }
            if a == 169 && b == 254 {
                return true
            }
            if a == 172 && (16...31).contains(b) {
                return true
            }
            if a == 192 && b == 168 {
                return true
            }
            if a == 100 && (64...127).contains(b) {
                return true
            }
        }
        return false
    }

    private static func decodeZipImages(from data: Data) throws(APIError) -> [GeneratedImage] {
        let entries: [ZipArchiveEntry]
        do {
            entries = try ZipArchiveReader.extractEntries(from: data)
        } catch {
            Log.network.error("ZIP 解包失败: \(String(describing: error))")
            throw .invalidResponse
        }

        let imageEntries = entries.filter { !$0.data.isEmpty && isLikelyImageEntry($0) }
        guard !imageEntries.isEmpty else {
            throw .invalidResponse
        }

        return imageEntries.enumerated().map { idx, entry in
            GeneratedImage(
                data: entry.data,
                index: idx,
                seed: nil,
                format: detectImageFormat(in: entry.data)
            )
        }
    }

    private static func decodeJSONImages(from data: Data) throws(APIError) -> [GeneratedImage] {
        if let official = try? JSONDecoder().decode(ImageGenerationJSONResponse.self, from: data),
            !official.images.isEmpty
        {
            var results: [GeneratedImage] = []
            results.reserveCapacity(official.images.count)
            for (offset, item) in official.images.enumerated() {
                let cleaned = stripDataURLPrefix(item.image)
                guard let imageData = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
                    !imageData.isEmpty
                else {
                    throw .invalidResponse
                }
                results.append(
                    GeneratedImage(
                        data: imageData,
                        index: item.index ?? offset,
                        seed: item.seed,
                        format: detectImageFormat(in: imageData)
                    )
                )
            }
            return results
        }

        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var base64Items: [String] = []
            if let dataArray = root["data"] as? [[String: Any]] {
                for item in dataArray {
                    if let raw = item["b64_json"] as? String, !raw.isEmpty {
                        base64Items.append(raw)
                    }
                }
            } else if let dataObject = root["data"] as? [String: Any],
                let raw = dataObject["b64_json"] as? String,
                !raw.isEmpty
            {
                base64Items.append(raw)
            }

            if !base64Items.isEmpty {
                var results: [GeneratedImage] = []
                results.reserveCapacity(base64Items.count)
                for (offset, raw) in base64Items.enumerated() {
                    let cleaned = stripDataURLPrefix(raw)
                    guard
                        let imageData = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters),
                        !imageData.isEmpty
                    else {
                        throw .invalidResponse
                    }
                    results.append(
                        GeneratedImage(
                            data: imageData,
                            index: offset,
                            seed: nil,
                            format: detectImageFormat(in: imageData)
                        )
                    )
                }
                return results
            }

            // 若载荷内含外链 URL，留给上层 resolveImagesPayload / 后台恢复外链拉取处理，不误判为 400 错误
            if extractRemoteImageURLs(from: data) == nil, Self.isWrappedErrorPayload(root) {
                let inferredStatus = Self.isNotFoundErrorPayload(root) ? 404 : 400
                throw APIError.from(status: inferredStatus, body: data)
            }
        }

        throw .invalidResponse
    }

    private static func isWrappedErrorPayload(_ root: [String: Any]) -> Bool {
        if let statusString = root["status"] as? String, statusString.lowercased() == "failed" {
            return true
        }
        if let errorValue = root["error"], !(errorValue is NSNull) {
            // `error: false` 或 `error: ""` 表示无错误，绝不误判为失败
            if let flag = errorValue as? Bool {
                if flag { return true }
            } else if let text = errorValue as? String {
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            } else if let number = errorValue as? NSNumber {
                if number.intValue != 0 { return true }
            } else {
                return true
            }
        }
        for key in ["detail", "message", "msg"] {
            if let value = root[key], !(value is NSNull) {
                if let text = value as? String, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    continue
                }
                return true
            }
        }
        return false
    }

    private static func isNotFoundErrorPayload(_ root: [String: Any]) -> Bool {
        if let errText = root["error"] as? String, errText.lowercased().contains("not found") {
            return true
        }
        return false
    }

    private static func stripDataURLPrefix(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("data:"),
            let comma = trimmed.firstIndex(of: ",")
        else {
            return trimmed
        }
        return String(trimmed[trimmed.index(after: comma)...])
    }

    private static func isLikelyImageEntry(_ entry: ZipArchiveEntry) -> Bool {
        if detectImageFormat(in: entry.data) != nil {
            return true
        }
        let lower = entry.filename.lowercased()
        return lower.hasSuffix(".png") || lower.hasSuffix(".webp") || lower.hasSuffix(".jpg")
            || lower.hasSuffix(".jpeg")
    }

    private static func firstNonWhitespaceByte(in data: Data) -> UInt8? {
        for byte in data {
            switch byte {
            case 0x20, 0x09, 0x0A, 0x0D:
                continue
            default:
                return byte
            }
        }
        return nil
    }

    private static func startsWith(_ data: Data, magic: [UInt8]) -> Bool {
        matches(data, atOffset: 0, magic: magic)
    }

    private static func matches(_ data: Data, atOffset offset: Int, magic: [UInt8]) -> Bool {
        guard data.count >= offset + magic.count else { return false }
        let start = data.index(data.startIndex, offsetBy: offset)
        for (idx, expected) in magic.enumerated() {
            if data[data.index(start, offsetBy: idx)] != expected {
                return false
            }
        }
        return true
    }
}

/// 对应 OpenAPI `image.ImageGenerationJsonResponse`。
private struct ImageGenerationJSONResponse: Decodable {
    struct ImageItem: Decodable {
        var image: String
        var index: Int?
        var seed: Int?
    }

    var images: [ImageItem]
}
