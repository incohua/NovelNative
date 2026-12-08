import CryptoKit
import Foundation
import NovelCore

/// 尚未编码或已携带预编码向量的风格参考图条目（支持普通源图、局部区域遮罩与官方 `.naiv4vibe` 预编码条目）。
nonisolated struct VibeSourceItem: Equatable, Identifiable, Sendable {
    let id: UUID
    /// 原始参考图字节；纯 `type: "encoding"` 的 `.naiv4vibe` 为 `nil`。
    var sourceImageData: Data? {
        didSet {
            sourceImageSHA256 = Self.computeSHA256(for: sourceImageData)
        }
    }
    /// 预计算的 `sourceImageData` SHA-256 摘要，避免 `View.body` 估算 Anlas 时重复同步哈希。
    private(set) var sourceImageSHA256: [UInt8]?
    /// 可选区域遮罩 PNG（白底表示待提取风格区域，黑底忽略）；设置后对应 `/ai/encode-vibe` 的 `mask` 字段。
    var maskData: Data? {
        didSet {
            maskSHA256 = Self.computeSHA256(for: maskData)
        }
    }
    /// 预计算的 `maskData` SHA-256 摘要，保证遮罩变更后命中独立缓存键。
    private(set) var maskSHA256: [UInt8]?
    /// 区域遮罩的矢量笔触状态（供重新打开编辑器时无损回显与继续撤销/重做）。
    var maskState: InpaintMaskState?
    /// 携带区域遮罩时是否按遮罩外接框自动裁剪（对应 `/ai/encode-vibe` 的 `crop_to_mask`）。
    var cropToMask: Bool
    /// 可选局部聚焦随机种子（对应 `/ai/encode-vibe` 的 `focus_seed`）。
    var focusSeed: Int?
    /// 可选信息提取随机种子（对应 `/ai/encode-vibe` 的 `info_extract_seed`）。
    var infoExtractSeed: Int?
    /// 可选缩略图字节（优先用于列表与预览展示）。
    var thumbnailData: Data?
    /// 可选显示名称（例如 `.naiv4vibe` 内的 `name`）。
    var displayName: String?
    /// 关联的官方 `.naiv4vibe` 预编码文件；命中当前模型且未覆写区域遮罩时可跳过 `/ai/encode-vibe` 实现 0 Anlas。
    var preencodedFile: VibeTransferFile?
    var strength: Double
    var informationExtracted: Double

    /// 兼容既有纯源图构造器。
    init(
        id: UUID = UUID(),
        sourceImageData: Data,
        strength: Double = 0.6,
        informationExtracted: Double = 1.0,
        maskData: Data? = nil,
        maskState: InpaintMaskState? = nil,
        cropToMask: Bool = true,
        focusSeed: Int? = nil,
        infoExtractSeed: Int? = nil
    ) {
        self.id = id
        self.sourceImageData = sourceImageData
        self.sourceImageSHA256 = Self.computeSHA256(for: sourceImageData)
        self.maskData = maskData
        self.maskSHA256 = Self.computeSHA256(for: maskData)
        self.maskState = maskState
        self.cropToMask = cropToMask
        self.focusSeed = focusSeed
        self.infoExtractSeed = infoExtractSeed
        self.thumbnailData = nil
        self.displayName = nil
        self.preencodedFile = nil
        self.strength = min(max(strength, 0.0), 1.0)
        self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
    }

    /// 完整构造器（支持纯预编码、源图 + 局部遮罩 + 预编码缓存与缩略图）。
    init(
        id: UUID = UUID(),
        sourceImageData: Data?,
        thumbnailData: Data? = nil,
        displayName: String? = nil,
        preencodedFile: VibeTransferFile? = nil,
        strength: Double = 0.6,
        informationExtracted: Double = 1.0,
        maskData: Data? = nil,
        maskState: InpaintMaskState? = nil,
        cropToMask: Bool = true,
        focusSeed: Int? = nil,
        infoExtractSeed: Int? = nil
    ) {
        self.id = id
        self.sourceImageData = sourceImageData
        self.sourceImageSHA256 = Self.computeSHA256(for: sourceImageData)
        self.maskData = maskData
        self.maskSHA256 = Self.computeSHA256(for: maskData)
        self.maskState = maskState
        self.cropToMask = cropToMask
        self.focusSeed = focusSeed
        self.infoExtractSeed = infoExtractSeed
        self.thumbnailData = thumbnailData
        self.displayName =
            displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            ? nil
            : displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preencodedFile = preencodedFile
        self.strength = min(max(strength, 0.0), 1.0)
        self.informationExtracted = min(max(informationExtracted, 0.0), 1.0)
    }

    private static func computeSHA256(for data: Data?) -> [UInt8]? {
        guard let data, !data.isEmpty else { return nil }
        return Array(SHA256.hash(data: data))
    }

    /// 是否已绘制有效的区域遮罩。
    var hasMask: Bool {
        maskData.map { !$0.isEmpty } ?? false
    }

    /// 供预览缩略图展示的图片字节（优先缩略图，其次源图）。
    var previewImageData: Data? {
        if let thumbnailData, !thumbnailData.isEmpty {
            return thumbnailData
        }
        if let sourceImageData, !sourceImageData.isEmpty {
            return sourceImageData
        }
        return nil
    }

    /// 供多模态看图反推分析的图片字节（优先清晰源图，仅纯编码无源图条目回退缩略图）。
    var analysisImageData: Data? {
        if let sourceImageData, !sourceImageData.isEmpty {
            return sourceImageData
        }
        if let thumbnailData, !thumbnailData.isEmpty {
            return thumbnailData
        }
        return nil
    }

    /// 无源图且仅含预编码向量时为 `true`（UI 需锁定 `informationExtracted`）。
    var isEncodingOnly: Bool {
        let hasSource = sourceImageData.map { !$0.isEmpty } ?? false
        return !hasSource && preencodedFile != nil
    }

    /// 是否已携带可直接导出为官方 `.naiv4vibe` 的预编码向量。
    var hasPreencodedVector: Bool {
        guard let preencodedFile else { return false }
        return !preencodedFile.supportedModelKeys.isEmpty
    }

    /// 构造与当前源图、区域遮罩及种子完整绑定的编码缓存键。
    func encodingCacheKey(for model: NovelImageModel) -> VibeEncodingCacheKey? {
        guard let digest = sourceImageSHA256 else { return nil }
        return VibeEncodingCacheKey(
            imageDigestBytes: digest,
            model: model,
            informationExtracted: informationExtracted,
            maskDigestBytes: maskSHA256,
            cropToMask: hasMask ? cropToMask : false,
            focusSeed: focusSeed,
            infoExtractSeed: infoExtractSeed
        )
    }

    /// 检索与目标模型和当前信息提取度匹配的预编码向量。
    /// 若已设置区域遮罩或自定义编码种子，强制退回在线按遮罩重新编码（不串用无遮罩预编码）；
    /// 若条目包含源图，要求提取度精确匹配（误差 `<= 0.005`），否则退回重新编码以响应滑杆调整。
    func resolvedPreencoded(for model: NovelImageModel) -> (data: Data, informationExtracted: Double)? {
        guard !hasMask, focusSeed == nil, infoExtractSeed == nil else {
            return nil
        }
        guard
            let hit = preencodedFile?.resolveEncoding(
                for: model,
                preferredInformationExtracted: informationExtracted
            )
        else {
            return nil
        }
        if !isEncodingOnly && abs(hit.informationExtracted - informationExtracted) > 0.005 {
            return nil
        }
        return hit
    }

    /// 判断该条目在指定模型下是否可用（有源图可在线编码，或预编码已覆盖该模型）。
    func supportsModel(_ model: NovelImageModel) -> Bool {
        if let sourceImageData, !sourceImageData.isEmpty {
            return true
        }
        return resolvedPreencoded(for: model) != nil
    }

    /// 从官方 `.naiv4vibe` 文件构造参考图条目。
    static func fromVibeTransferFile(
        _ file: VibeTransferFile,
        strength: Double? = nil,
        informationExtracted: Double? = nil
    ) -> VibeSourceItem {
        VibeSourceItem(
            sourceImageData: file.decodedImageData(),
            thumbnailData: file.decodedThumbnailData(),
            displayName: file.name,
            preencodedFile: file.supportedModelKeys.isEmpty ? nil : file,
            strength: strength ?? file.defaultStrength,
            informationExtracted: informationExtracted ?? file.defaultInformationExtracted
        )
    }

    /// 从原图元数据解析出的内嵌 `VibeReference` 构造免重新编码（0 Anlas）条目。
    static func fromEmbeddedVibeReference(
        _ reference: VibeReference,
        model: NovelImageModel,
        index: Int
    ) -> VibeSourceItem {
        let modelKey = VibeModelKey.key(for: model) ?? VibeModelKey.v45Full
        let displayName = String(localized: "内嵌 Vibe \((index + 1).formatted())")
        let record = VibeTransferFile.EncodingRecord(
            encoding: reference.encodedData.base64EncodedString(),
            params: VibeTransferFile.EncodingParams(informationExtracted: reference.informationExtracted)
        )
        let vibeFile = VibeTransferFile(
            type: .encoding,
            id: UUID().uuidString.lowercased(),
            encodings: [modelKey: ["embedded": record]],
            name: displayName,
            importInfo: VibeTransferFile.ImportInfo(
                model: model.rawIdentifier,
                informationExtracted: reference.informationExtracted,
                strength: reference.strength
            )
        )
        return VibeSourceItem(
            sourceImageData: nil,
            thumbnailData: nil,
            displayName: displayName,
            preencodedFile: vibeFile,
            strength: reference.strength,
            informationExtracted: reference.informationExtracted
        )
    }
}
