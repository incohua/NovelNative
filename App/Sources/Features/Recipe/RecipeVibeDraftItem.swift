import Foundation
import NovelCore

/// 配方编辑器中单条 Vibe 风格参考图的草稿状态（支持新选取图片字节、已落盘文件及官方 `.naiv4vibe` 预编码文件）。
nonisolated struct RecipeVibeDraftItem: Identifiable, Equatable, Sendable {
    var id: UUID
    /// 已落盘于 `RecipeImages/` 的源图或缩略图文件名；新选取尚未保存时为 `nil`。
    var existingFileName: String?
    /// 新选取的源图字节（或纯预编码条目的缩略图字节）；保留已有文件时为 `nil`。
    var imageData: Data?
    /// 可选显示名称。
    var displayName: String?
    /// 已落盘于 `RecipeImages/` 的 `.naiv4vibe` 预编码文件名。
    var existingPreencodedFileName: String?
    /// 新导入的官方 `.naiv4vibe` 预编码对象（保存时写入 `RecipeImages/`）。
    var preencodedFile: VibeTransferFile?
    /// 已知预编码覆盖的官方模型键。
    var preencodedModelKeys: [String]
    /// 已知预编码覆盖的 `"<modelKey>@<quantizedExtract>"` 签名列表。
    var preencodedSignatures: [String]?
    /// 是否为无源图的纯预编码条目（编辑表单中锁定 `informationExtracted`）。
    var isEncodingOnly: Bool
    var strength: Double
    var informationExtracted: Double

    init(
        id: UUID = UUID(),
        existingFileName: String? = nil,
        imageData: Data? = nil,
        displayName: String? = nil,
        existingPreencodedFileName: String? = nil,
        preencodedFile: VibeTransferFile? = nil,
        preencodedModelKeys: [String] = [],
        preencodedSignatures: [String]? = nil,
        isEncodingOnly: Bool = false,
        strength: Double = 0.6,
        informationExtracted: Double = 1.0
    ) {
        self.id = id
        self.existingFileName = existingFileName?.isEmpty == true ? nil : existingFileName
        self.imageData = imageData
        self.displayName =
            displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            ? nil
            : displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.existingPreencodedFileName =
            existingPreencodedFileName?.isEmpty == true ? nil : existingPreencodedFileName
        self.preencodedFile = preencodedFile
        let mergedKeys = preencodedFile?.supportedModelKeys ?? preencodedModelKeys
        self.preencodedModelKeys = Array(Set(mergedKeys)).sorted()
        let mergedSignatures = preencodedFile?.supportedEncodingSignatures ?? preencodedSignatures
        self.preencodedSignatures = mergedSignatures.map { Array(Set($0)).sorted() }
        self.isEncodingOnly = isEncodingOnly
        self.strength = min(max(strength, 0.0), 1.0)
        self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
    }

    init(attachment: StylePresetVibeAttachment) {
        self.init(
            id: attachment.id,
            existingFileName: attachment.imageFileName,
            imageData: nil,
            displayName: attachment.displayName,
            existingPreencodedFileName: attachment.preencodedFileName,
            preencodedFile: nil,
            preencodedModelKeys: attachment.preencodedModelKeys,
            preencodedSignatures: attachment.preencodedSignatures,
            isEncodingOnly: attachment.isEncodingOnly,
            strength: attachment.strength,
            informationExtracted: attachment.informationExtracted
        )
    }

    /// 是否拥有预编码向量（无论是已落盘还是待保存）。
    var hasPreencodedVector: Bool {
        if let preencodedFile, !preencodedFile.supportedModelKeys.isEmpty {
            return true
        }
        return existingPreencodedFileName != nil && !preencodedModelKeys.isEmpty
    }

    /// 从官方 `.naiv4vibe` 文件构造配方草稿条目。
    static func fromVibeTransferFile(
        _ file: VibeTransferFile,
        strength: Double? = nil,
        informationExtracted: Double? = nil
    ) -> RecipeVibeDraftItem {
        let sourceData = file.decodedImageData()
        let thumbData = file.decodedThumbnailData()
        let hasSource = sourceData.map { !$0.isEmpty } ?? false
        let hasPreencoded = !file.supportedModelKeys.isEmpty
        return RecipeVibeDraftItem(
            existingFileName: nil,
            imageData: hasSource ? sourceData : thumbData,
            displayName: file.name,
            existingPreencodedFileName: nil,
            preencodedFile: hasPreencoded ? file : nil,
            preencodedModelKeys: file.supportedModelKeys,
            preencodedSignatures: hasPreencoded ? file.supportedEncodingSignatures : nil,
            isEncodingOnly: !hasSource && hasPreencoded,
            strength: strength ?? file.defaultStrength,
            informationExtracted: informationExtracted ?? file.defaultInformationExtracted
        )
    }
}
