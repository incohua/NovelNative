import Foundation
import NovelCore

/// 统一画风配方附带的风格参考图（Vibe Transfer）配置；图像与预编码 `.naiv4vibe` 均保存在独立目录 `RecipeImages/`。
nonisolated struct StylePresetVibeAttachment: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    /// 源图或缩略图文件名（存储于 `RecipeImages/`）；纯 `encoding` 无缩略图时可为空串。
    var imageFileName: String
    var strength: Double
    var informationExtracted: Double
    /// 可选显示名称（例如导入 `.naiv4vibe` 中的 `name`）。
    var displayName: String?
    /// 落盘于 `RecipeImages/` 的 `.naiv4vibe` 预编码文件名；存在时可实现 0-Anlas 跨冷启动复用。
    var preencodedFileName: String?
    /// 预编码文件覆盖的官方模型键列表（如 `["v4-5full"]`），供主线程 O(1) 估算 Anlas 与模型校验而无需读盘。
    var preencodedModelKeys: [String]
    /// 预编码文件覆盖的 `"<modelKey>@<quantizedExtract>"` 签名列表；非 `nil` 时用于校验带源图条目修改提取度后是否命中缓存。
    var preencodedSignatures: [String]?
    /// 是否为无源图的纯预编码条目（`imageFileName` 若非空仅代表缩略图）。
    var isEncodingOnly: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case imageFileName
        case strength
        case informationExtracted
        case displayName
        case preencodedFileName
        case preencodedModelKeys
        case preencodedSignatures
        case isEncodingOnly
    }

    init(
        id: UUID = UUID(),
        imageFileName: String,
        strength: Double = 0.6,
        informationExtracted: Double = 1.0,
        displayName: String? = nil,
        preencodedFileName: String? = nil,
        preencodedModelKeys: [String] = [],
        preencodedSignatures: [String]? = nil,
        isEncodingOnly: Bool = false
    ) {
        self.id = id
        self.imageFileName = imageFileName
        self.strength = min(max(strength, 0.0), 1.0)
        self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
        self.displayName =
            displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            ? nil
            : displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preencodedFileName = preencodedFileName?.isEmpty == true ? nil : preencodedFileName
        self.preencodedModelKeys = Array(Set(preencodedModelKeys)).sorted()
        self.preencodedSignatures = preencodedSignatures.map { Array(Set($0)).sorted() }
        self.isEncodingOnly = isEncodingOnly
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        imageFileName = try container.decodeIfPresent(String.self, forKey: .imageFileName) ?? ""
        let rawStrength = try container.decodeIfPresent(Double.self, forKey: .strength) ?? 0.6
        let rawExtract = try container.decodeIfPresent(Double.self, forKey: .informationExtracted) ?? 1.0
        strength = min(max(rawStrength, 0.0), 1.0)
        informationExtracted = min(max(rawExtract, 0.0), 1.0)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        preencodedFileName = try container.decodeIfPresent(String.self, forKey: .preencodedFileName)
        preencodedModelKeys =
            try container.decodeIfPresent([String].self, forKey: .preencodedModelKeys) ?? []
        preencodedSignatures = try container.decodeIfPresent([String].self, forKey: .preencodedSignatures)
        isEncodingOnly = try container.decodeIfPresent(Bool.self, forKey: .isEncodingOnly) ?? false
    }

    /// 判断在 O(1) 内存态下是否已包含给定模型（以及带源图条目当前提取度）的预编码向量。
    func hasPreencodedVector(
        for model: NovelImageModel,
        informationExtracted overrideExtract: Double? = nil
    ) -> Bool {
        guard let preencodedFileName, !preencodedFileName.isEmpty,
            let modelKey = VibeModelKey.key(for: model)
        else {
            return false
        }
        guard preencodedModelKeys.contains(modelKey) else {
            return false
        }
        if isEncodingOnly {
            return true
        }
        if let preencodedSignatures {
            let targetExtract = overrideExtract ?? self.informationExtracted
            let targetSignature = VibeTransferFile.encodingSignature(
                modelKey: modelKey,
                informationExtracted: targetExtract
            )
            return preencodedSignatures.contains(targetSignature)
        }
        return true
    }

    /// 判断在指定模型下是否可用（非纯编码或预编码已覆盖当前模型）。
    func supportsModel(_ model: NovelImageModel) -> Bool {
        if !isEncodingOnly && !imageFileName.isEmpty {
            return true
        }
        return hasPreencodedVector(for: model)
    }
}
