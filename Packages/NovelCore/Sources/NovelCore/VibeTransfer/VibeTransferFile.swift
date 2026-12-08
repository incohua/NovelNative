import CryptoKit
import Foundation

/// 对齐 NovelAI 官方单文件 `.naiv4vibe` Schema（`identifier == "novelai-vibe-transfer"`）。
public struct VibeTransferFile: Codable, Equatable, Hashable, Sendable {
    public static let expectedIdentifier = "novelai-vibe-transfer"
    public static let supportedVersion = 1

    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case encoding
        case image
    }

    public struct EncodingParams: Codable, Equatable, Hashable, Sendable {
        public var informationExtracted: Double
        public var mask: String?

        enum CodingKeys: String, CodingKey {
            case informationExtracted = "information_extracted"
            case mask
        }

        public init(informationExtracted: Double = 1.0, mask: String? = nil) {
            self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
            self.mask = mask
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let rawExtract = try container.decodeIfPresent(Double.self, forKey: .informationExtracted) ?? 1.0
            self.informationExtracted = min(max(rawExtract, 0.0), 1.0)
            self.mask = try container.decodeIfPresent(String.self, forKey: .mask)
        }
    }

    public struct EncodingRecord: Codable, Equatable, Hashable, Sendable {
        public var encoding: String
        public var params: EncodingParams?

        public init(encoding: String, params: EncodingParams? = nil) {
            self.encoding = encoding
            self.params = params
        }
    }

    public struct ImportInfo: Codable, Equatable, Hashable, Sendable {
        public var model: String?
        public var informationExtracted: Double?
        public var strength: Double?
        public var mask: String?

        enum CodingKeys: String, CodingKey {
            case model
            case informationExtracted = "information_extracted"
            case strength
            case mask
        }

        public init(
            model: String? = nil,
            informationExtracted: Double? = nil,
            strength: Double? = nil,
            mask: String? = nil
        ) {
            self.model = model
            self.informationExtracted = informationExtracted.map { min(max($0, 0.0), 1.0) }
            self.strength = strength.map { min(max($0, 0.0), 1.0) }
            self.mask = mask
        }
    }

    public var identifier: String
    public var version: Int
    public var type: Kind
    public var id: String
    public var image: String?
    public var encodings: [String: [String: EncodingRecord]]
    public var name: String?
    public var thumbnail: String?
    public var createdAt: Int64?
    public var importInfo: ImportInfo?

    enum CodingKeys: String, CodingKey {
        case identifier
        case version
        case type
        case id
        case image
        case encodings
        case name
        case thumbnail
        case createdAt
        case importInfo
    }

    public init(
        identifier: String = VibeTransferFile.expectedIdentifier,
        version: Int = VibeTransferFile.supportedVersion,
        type: Kind,
        id: String,
        image: String? = nil,
        encodings: [String: [String: EncodingRecord]] = [:],
        name: String? = nil,
        thumbnail: String? = nil,
        createdAt: Int64? = nil,
        importInfo: ImportInfo? = nil
    ) {
        self.identifier = identifier
        self.version = version
        self.type = type
        self.id = id
        self.image = image
        self.encodings = encodings
        self.name = name
        self.thumbnail = thumbnail
        self.createdAt = createdAt
        self.importInfo = importInfo
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        identifier = try container.decode(String.self, forKey: .identifier)
        version = try container.decode(Int.self, forKey: .version)
        type = try container.decode(Kind.self, forKey: .type)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        image = try container.decodeIfPresent(String.self, forKey: .image)
        encodings =
            try container.decodeIfPresent([String: [String: EncodingRecord]].self, forKey: .encodings) ?? [:]
        name = try container.decodeIfPresent(String.self, forKey: .name)
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        createdAt = try container.decodeIfPresent(Int64.self, forKey: .createdAt)
        importInfo = try container.decodeIfPresent(ImportInfo.self, forKey: .importInfo)
    }

    /// 严格校验标识、版本号及所有预编码 Base64 载荷合法性。
    public func validate() throws(VibeTransferError) {
        guard identifier == Self.expectedIdentifier else {
            throw .unsupportedIdentifier(identifier)
        }
        guard version == Self.supportedVersion else {
            throw .unsupportedVersion(version)
        }

        var validEncodingCount = 0
        for (_, paramMap) in encodings {
            for (_, record) in paramMap {
                guard let decoded = Self.decodeBase64Payload(record.encoding), !decoded.isEmpty else {
                    throw .invalidBase64Encoding
                }
                validEncodingCount += 1
            }
        }

        switch type {
        case .encoding:
            guard validEncodingCount > 0 else {
                throw .invalidBase64Encoding
            }
        case .image:
            if let image, !image.isEmpty {
                guard let decoded = Self.decodeBase64Payload(image), !decoded.isEmpty else {
                    throw .invalidBase64Encoding
                }
            } else if validEncodingCount == 0 {
                throw .invalidBase64Encoding
            }
        }
    }

    /// 该文件当前包含有效预编码向量的模型键列表（已排序）。
    public var supportedModelKeys: [String] {
        encodings.compactMap { key, paramMap in
            paramMap.values.contains(where: { !$0.encoding.isEmpty }) ? key : nil
        }
        .sorted()
    }

    /// 该文件已包含的所有 `"<modelKey>@<quantizedExtract>"` 预编码签名列表（已排序），
    /// 供主线程 O(1) 校验指定模型与信息提取度是否命中缓存而无需读盘。
    public var supportedEncodingSignatures: [String] {
        var signatures = Set<String>()
        for (modelKey, paramMap) in encodings {
            for record in paramMap.values where !record.encoding.isEmpty {
                let extract = record.params?.informationExtracted ?? 1.0
                signatures.insert(Self.encodingSignature(modelKey: modelKey, informationExtracted: extract))
            }
        }
        return signatures.sorted()
    }

    /// 生成 `"<modelKey>@<quantizedExtract>"` 格式的预编码查找签名。
    public static func encodingSignature(modelKey: String, informationExtracted: Double) -> String {
        let quantized = Int((min(max(informationExtracted, 0.0), 1.0) * 100).rounded())
        return "\(modelKey)@\(quantized)"
    }

    /// 生成指定模型与提取度的预编码查找签名；不支持 Vibe 的模型返回 `nil`。
    public static func encodingSignature(for model: NovelImageModel, informationExtracted: Double) -> String? {
        guard let modelKey = VibeModelKey.key(for: model) else { return nil }
        return encodingSignature(modelKey: modelKey, informationExtracted: informationExtracted)
    }

    /// 推荐初始参考强度（0.0...1.0，默认 0.6）。
    public var defaultStrength: Double {
        min(max(importInfo?.strength ?? 0.6, 0.0), 1.0)
    }

    /// 推荐初始信息提取度（0.0...1.0，优先 `importInfo`，其次按 V4.5 Full → V4.5 Curated → 任意条目回退）。
    public var defaultInformationExtracted: Double {
        if let value = importInfo?.informationExtracted {
            return min(max(value, 0.0), 1.0)
        }
        let preferredOrder = [VibeModelKey.v45Full, VibeModelKey.v45Curated]
        for modelKey in preferredOrder {
            if let paramMap = encodings[modelKey],
                let firstKey = paramMap.keys.sorted().first,
                let extract = paramMap[firstKey]?.params?.informationExtracted
            {
                return min(max(extract, 0.0), 1.0)
            }
        }
        for modelKey in encodings.keys.sorted() {
            if let paramMap = encodings[modelKey],
                let firstKey = paramMap.keys.sorted().first,
                let extract = paramMap[firstKey]?.params?.informationExtracted
            {
                return min(max(extract, 0.0), 1.0)
            }
        }
        return 1.0
    }

    /// 解码 `type == .image` 携带的源图字节（兼容 Data URL 与裸 Base64）。
    public func decodedImageData() -> Data? {
        guard let image, !image.isEmpty else { return nil }
        return Self.decodeBase64Payload(image)
    }

    /// 解码可选缩略图字节（兼容 `data:image/png;base64,...` / `data:image/webp;base64,...` 与裸 Base64）。
    public func decodedThumbnailData() -> Data? {
        guard let thumbnail, !thumbnail.isEmpty else { return nil }
        return Self.decodeBase64Payload(thumbnail)
    }

    /// 按目标模型与期望提取度检索可免重编码直接提交的预编码向量。
    /// - 当 `type == .image`（拥有源图）且传入 `preferredInformationExtracted` 时，要求误差 `<= 0.005` 才命中，
    ///   避免用户拉动提取度滑杆后仍静默复用旧提取度向量；
    /// - 当 `type == .encoding`（无源图）时，返回最接近 `preferredInformationExtracted` 的有效预编码向量。
    public func resolveEncoding(
        for model: NovelImageModel,
        preferredInformationExtracted: Double? = nil
    ) -> (data: Data, informationExtracted: Double)? {
        guard let modelKey = VibeModelKey.key(for: model),
            let paramMap = encodings[modelKey],
            !paramMap.isEmpty
        else {
            return nil
        }

        let sortedKeys = paramMap.keys.sorted()
        var candidates: [(data: Data, informationExtracted: Double)] = []
        candidates.reserveCapacity(sortedKeys.count)
        for key in sortedKeys {
            guard let record = paramMap[key],
                let data = Self.decodeBase64Payload(record.encoding),
                !data.isEmpty
            else {
                continue
            }
            let extract = min(max(record.params?.informationExtracted ?? 1.0, 0.0), 1.0)
            candidates.append((data, extract))
        }

        guard !candidates.isEmpty else { return nil }
        guard let preferred = preferredInformationExtracted.map({ min(max($0, 0.0), 1.0) }) else {
            return candidates.first
        }

        if let exact = candidates.first(where: { abs($0.informationExtracted - preferred) <= 0.005 }) {
            return exact
        }

        if type == .image && decodedImageData() != nil {
            return nil
        }

        return candidates.min { lhs, rhs in
            abs(lhs.informationExtracted - preferred) < abs(rhs.informationExtracted - preferred)
        }
    }

    /// 基于单个模型的预编码向量构造官方兼容 `.naiv4vibe` 文件。
    public static func makePreencoded(
        encodedData: Data,
        model: NovelImageModel,
        informationExtracted: Double = 1.0,
        strength: Double = 0.6,
        sourceImageData: Data? = nil,
        thumbnailData: Data? = nil,
        name: String? = nil,
        createdAt: Int64? = nil
    ) -> VibeTransferFile? {
        guard !encodedData.isEmpty, let modelKey = VibeModelKey.key(for: model) else {
            return nil
        }
        let clampedExtract = min(max(informationExtracted, 0.0), 1.0)
        let clampedStrength = min(max(strength, 0.0), 1.0)
        let idSource = sourceImageData ?? encodedData
        let fileID = sha256Hex(idSource)
        let paramKey = makeParameterKey(informationExtracted: clampedExtract, mask: nil)
        let record = EncodingRecord(
            encoding: encodedData.base64EncodedString(),
            params: EncodingParams(informationExtracted: clampedExtract)
        )
        let timestamp = createdAt ?? Int64(Date.now.timeIntervalSince1970 * 1_000)

        return VibeTransferFile(
            type: .encoding,
            id: fileID,
            image: nil,
            encodings: [modelKey: [paramKey: record]],
            name: name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            thumbnail: thumbnailData.map(Self.encodeThumbnailDataURL),
            createdAt: timestamp,
            importInfo: ImportInfo(
                model: model.rawIdentifier,
                informationExtracted: clampedExtract,
                strength: clampedStrength
            )
        )
    }

    /// 基于源图构造尚未编码的 `type: "image"` 官方结构（用于配方卡携带未编码参考图）。
    public static func makeImageOnly(
        imageData: Data,
        strength: Double = 0.6,
        informationExtracted: Double = 1.0,
        name: String? = nil,
        createdAt: Int64? = nil
    ) -> VibeTransferFile? {
        guard !imageData.isEmpty else { return nil }
        let clampedExtract = min(max(informationExtracted, 0.0), 1.0)
        let clampedStrength = min(max(strength, 0.0), 1.0)
        let timestamp = createdAt ?? Int64(Date.now.timeIntervalSince1970 * 1_000)
        return VibeTransferFile(
            type: .image,
            id: sha256Hex(imageData),
            image: imageData.base64EncodedString(),
            encodings: [:],
            name: name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            thumbnail: nil,
            createdAt: timestamp,
            importInfo: ImportInfo(
                model: nil,
                informationExtracted: clampedExtract,
                strength: clampedStrength
            )
        )
    }

    /// 将新编码出的向量无损合并到当前 `.naiv4vibe` 文件（保留其他模型键下的历史编码）。
    public func mergingEncoding(
        _ encodedData: Data,
        for model: NovelImageModel,
        informationExtracted: Double,
        strength: Double? = nil,
        thumbnailData: Data? = nil
    ) -> VibeTransferFile {
        guard !encodedData.isEmpty, let modelKey = VibeModelKey.key(for: model) else {
            return self
        }
        let clampedExtract = min(max(informationExtracted, 0.0), 1.0)
        var copy = self
        var modelEncodings = copy.encodings[modelKey] ?? [:]
        let paramKey = Self.makeParameterKey(informationExtracted: clampedExtract, mask: nil)
        modelEncodings[paramKey] = EncodingRecord(
            encoding: encodedData.base64EncodedString(),
            params: EncodingParams(informationExtracted: clampedExtract)
        )
        copy.encodings[modelKey] = modelEncodings
        if copy.thumbnail == nil, let thumbnailData, !thumbnailData.isEmpty {
            copy.thumbnail = Self.encodeThumbnailDataURL(thumbnailData)
        }
        if let strength {
            var info = copy.importInfo ?? ImportInfo()
            info.model = model.rawIdentifier
            info.informationExtracted = clampedExtract
            info.strength = min(max(strength, 0.0), 1.0)
            copy.importInfo = info
        }
        return copy
    }

    /// 剥离原始源图字节并转为轻量可分享的 `type: "encoding"` 版本（仅保留预编码向量与缩略图）。
    public func strippedToEncodingOnly(thumbnailData: Data? = nil) -> VibeTransferFile? {
        guard !supportedModelKeys.isEmpty else { return nil }
        var copy = self
        copy.type = .encoding
        copy.image = nil
        if copy.thumbnail == nil, let thumbnailData, !thumbnailData.isEmpty {
            copy.thumbnail = Self.encodeThumbnailDataURL(thumbnailData)
        }
        return copy
    }

    static func decodeBase64Payload(_ raw: String) -> Data? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base64Part: String
        if trimmed.hasPrefix("data:"), let commaIndex = trimmed.firstIndex(of: ",") {
            base64Part = String(trimmed[trimmed.index(after: commaIndex)...])
        } else {
            base64Part = trimmed
        }
        return Data(base64Encoded: base64Part, options: [.ignoreUnknownCharacters])
    }

    static func encodeThumbnailDataURL(_ data: Data) -> String {
        let mime: String
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            mime = "image/png"
        } else if data.count >= 12,
            data.prefix(4).elementsEqual([0x52, 0x49, 0x46, 0x46]),
            data[8..<12].elementsEqual([0x57, 0x45, 0x42, 0x50])
        {
            mime = "image/webp"
        } else {
            mime = "image/jpeg"
        }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        let hexChars: [Character] = [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
        ]
        var output = ""
        output.reserveCapacity(64)
        for byte in digest {
            output.append(hexChars[Int(byte >> 4)])
            output.append(hexChars[Int(byte & 0x0F)])
        }
        return output
    }

    private static func makeParameterKey(informationExtracted: Double, mask: String?) -> String {
        let quantized = Int((min(max(informationExtracted, 0.0), 1.0) * 100).rounded())
        let seed = "information_extracted:\(quantized)|mask:\(mask ?? "")"
        return sha256Hex(Data(seed.utf8))
    }
}

extension String {
    fileprivate var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
