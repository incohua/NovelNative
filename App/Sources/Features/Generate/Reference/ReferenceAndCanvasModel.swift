import Foundation
import NovelCore
import Observation

/// 参考图、Vibe 编码 LRU 缓存与局部重绘/涂鸦画布子域 Model：
/// 独立守住 `referenceDraft`、Vibe 编码内存缓存与 `inpaintMaskState` / `activeFocusedInpaintContext` 的生命周期边界，
/// 防止「切图生图误清 Vibe」或「新图精修残留旧聚焦上下文」等跨子域状态互踩。
@MainActor
@Observable
final class ReferenceAndCanvasModel {
    private struct RecipeVibeLookupKey: Hashable {
        let attachmentID: UUID
        let fileName: String
        let modelIdentifier: String
        let quantizedInformationExtracted: Int
    }

    private static let maxVibeCacheEntries = 48
    private static let maxRecipeVibeKeyCacheEntries = 64

    var referenceDraft = ReferenceDraft()
    var inpaintMaskState = InpaintMaskState()
    var activeFocusedInpaintContext: FocusedInpaintContext?
    var activeInpaintSession: GenerateModel.InpaintSessionPayload?
    var activeSketchSession: GenerateModel.SketchSessionPayload?
    private(set) var vibeCacheHitCount = 0

    private let recipeImageFiles: any GalleryImageFileStore
    @ObservationIgnored private var vibeEncodingCache: [VibeEncodingCacheKey: Data] = [:]
    @ObservationIgnored private var vibeEncodingCacheOrder: [VibeEncodingCacheKey] = []
    @ObservationIgnored private var recipeVibeKeyCache: [RecipeVibeLookupKey: VibeEncodingCacheKey] = [:]

    init(recipeImageFiles: any GalleryImageFileStore) {
        self.recipeImageFiles = recipeImageFiles
    }

    /// 响应系统内存警告：释放全部内存态 Vibe 编码缓存，压低驻留峰值。
    func handleMemoryWarning() {
        vibeEncodingCache.removeAll()
        vibeEncodingCacheOrder.removeAll()
        recipeVibeKeyCache.removeAll()
    }

    /// 删除孤立配方文件后同步清理对应的配方 Vibe 缓存键。
    func pruneRecipeVibeCache(removingFileNames orphanFileNames: Set<String>) {
        guard !orphanFileNames.isEmpty else { return }
        recipeVibeKeyCache = recipeVibeKeyCache.filter { !orphanFileNames.contains($0.key.fileName) }
    }

    /// 仅清空参考图草稿（风格参考与精准参考），不触碰图生图底图与蒙版。
    func clearReferenceItemsOnly() {
        referenceDraft.vibeItems = []
        referenceDraft.preciseItems = []
        referenceDraft.normalizeVibeStrength = false
    }

    /// 仅清空图生图底图、蒙版与聚焦重绘上下文，保留已有风格参考（Vibe）与精准参考不误伤。
    func clearImg2ImgAndInpaintContextOnly() {
        referenceDraft.img2imgSourceData = nil
        referenceDraft.img2imgMaskData = nil
        inpaintMaskState = InpaintMaskState()
        activeFocusedInpaintContext = nil
    }

    /// 彻底重置所有参考图草稿、重绘蒙版与聚焦上下文（用于重置参数或切入全新作品上下文）。
    func resetAll() {
        referenceDraft = ReferenceDraft()
        inpaintMaskState = InpaintMaskState()
        activeFocusedInpaintContext = nil
    }

    /// 统计当前生图配置中尚未命中内存或预编码缓存、需要真实调用 `/ai/encode-vibe` 的张数（供 Anlas 估算使用）。
    func uncachedVibeCountForAnlas(
        supportsVibeTransfer: Bool,
        baseParams: ImageGenerationParams,
        recipeAttachments: [StylePresetVibeAttachment]
    ) -> Int {
        guard supportsVibeTransfer else { return 0 }
        if baseParams.directorReferences.contains(where: \.isEnabled) || referenceDraft.hasEnabledPreciseReferences {
            return 0
        }
        if !referenceDraft.vibeItems.isEmpty {
            return referenceDraft.vibeItems.prefix(VibeReference.maxCount).reduce(into: 0) { count, item in
                if item.resolvedPreencoded(for: baseParams.model) != nil {
                    return
                }
                guard let key = item.encodingCacheKey(for: baseParams.model) else {
                    return
                }
                if vibeEncodingCache[key] == nil {
                    count += 1
                }
            }
        }
        if baseParams.img2img != nil {
            return 0
        }
        guard !recipeAttachments.isEmpty else { return 0 }
        return recipeAttachments.reduce(into: 0) { count, attachment in
            if attachment.hasPreencodedVector(
                for: baseParams.model,
                informationExtracted: attachment.informationExtracted
            ) {
                return
            }
            guard !attachment.isEncodingOnly, !attachment.imageFileName.isEmpty else {
                return
            }
            let quantizedExtract = Int((min(max(attachment.informationExtracted, 0.0), 1.0) * 100).rounded())
            let lookupKey = RecipeVibeLookupKey(
                attachmentID: attachment.id,
                fileName: attachment.imageFileName,
                modelIdentifier: baseParams.model.rawIdentifier,
                quantizedInformationExtracted: quantizedExtract
            )
            if let cachedKey = recipeVibeKeyCache[lookupKey], vibeEncodingCache[cachedKey] != nil {
                return
            }
            count += 1
        }
    }

    /// 解析本次生图实际生效的 Vibe 源图：
    /// 手动在参考图面板配置了 Vibe 时优先使用手动图；若未启用互斥的图生图或精准参考，则读取当前激活配方的 Vibe 参考图。
    func effectiveVibeSourceItems(
        for baseParams: ImageGenerationParams,
        recipeAttachments: [StylePresetVibeAttachment]
    ) -> [VibeSourceItem] {
        let hasEnabledDirectorRefs =
            baseParams.directorReferences.contains(where: \.isEnabled) || referenceDraft.hasEnabledPreciseReferences
        if hasEnabledDirectorRefs {
            return []
        }
        if !referenceDraft.vibeItems.isEmpty {
            return referenceDraft.vibeItems
        }
        if baseParams.img2img != nil {
            return []
        }
        guard !recipeAttachments.isEmpty else {
            return []
        }
        return recipeAttachments.compactMap { attachment in
            let imageData: Data?
            if !attachment.imageFileName.isEmpty {
                do {
                    let loaded = try recipeImageFiles.loadImageData(fileName: attachment.imageFileName)
                    imageData = loaded.isEmpty ? nil : loaded
                } catch {
                    Log.storage.error("读取配方 Vibe 参考图失败: \(String(describing: error))")
                    imageData = nil
                }
            } else {
                imageData = nil
            }
            let preencodedFile: VibeTransferFile?
            if let preencodedFileName = attachment.preencodedFileName,
                !preencodedFileName.isEmpty,
                let raw = try? recipeImageFiles.loadImageData(fileName: preencodedFileName),
                let doc = try? VibeTransferDocument.decode(from: raw)
            {
                preencodedFile = doc.files.first
            } else {
                preencodedFile = nil
            }
            guard imageData != nil || preencodedFile != nil else { return nil }
            return VibeSourceItem(
                id: attachment.id,
                sourceImageData: attachment.isEncodingOnly ? nil : imageData,
                thumbnailData: attachment.isEncodingOnly ? imageData : nil,
                displayName: attachment.displayName,
                preencodedFile: preencodedFile,
                strength: attachment.strength,
                informationExtracted: attachment.informationExtracted
            )
        }
    }

    /// 解析并按需调用 `/ai/encode-vibe` 补齐本次生图所需的 Vibe 编码向量，同时维护 LRU 内存缓存与配方预编码回填。
    /// 支持传入排队快照的 `manualVibeItemsOverride` / `hasEnabledPreciseReferencesOverride`，避免排队任务被实时草稿污染。
    func resolveVibeReferencesIfNeeded(
        service: any ImageService,
        baseParams: ImageGenerationParams,
        recipeAttachments: [StylePresetVibeAttachment],
        manualVibeItemsOverride: [VibeSourceItem]? = nil,
        hasEnabledPreciseReferencesOverride: Bool? = nil,
        onPersistRecipePreencoding: (UUID, String, [String], [String]) -> Void
    ) async throws(APIError) -> [VibeReference] {
        let effectiveHasPreciseRefs = hasEnabledPreciseReferencesOverride ?? referenceDraft.hasEnabledPreciseReferences
        let hasEnabledDirectorRefs =
            baseParams.directorReferences.contains(where: \.isEnabled) || effectiveHasPreciseRefs
        if hasEnabledDirectorRefs {
            return []
        }
        let effectiveManualVibes = manualVibeItemsOverride ?? referenceDraft.vibeItems
        if !effectiveManualVibes.isEmpty {
            guard !baseParams.model.isV5Family else {
                return []
            }
            let manualItems = Array(effectiveManualVibes.prefix(VibeReference.maxCount))
            let keys = await Self.buildManualVibeCacheKeys(items: manualItems, model: baseParams.model)
            var resolved: [VibeReference] = []
            resolved.reserveCapacity(manualItems.count)
            for (item, optionalKey) in zip(manualItems, keys) {
                if let preencoded = item.resolvedPreencoded(for: baseParams.model) {
                    vibeCacheHitCount += 1
                    resolved.append(
                        VibeReference(
                            encodedData: preencoded.data,
                            strength: item.strength,
                            informationExtracted: preencoded.informationExtracted
                        )
                    )
                    continue
                }

                guard let sourceData = item.sourceImageData, !sourceData.isEmpty, let key = optionalKey else {
                    continue
                }
                let encoded: Data
                if let cached = vibeEncodingCache[key] {
                    vibeCacheHitCount += 1
                    encoded = cached
                } else {
                    let req = await Self.makeEncodeVibeRequest(
                        imageData: sourceData,
                        model: baseParams.model,
                        informationExtracted: item.informationExtracted,
                        maskData: item.maskData,
                        cropToMask: item.hasMask ? item.cropToMask : nil,
                        focusSeed: item.focusSeed,
                        infoExtractSeed: item.infoExtractSeed
                    )
                    encoded = try await service.encodeVibe(req)
                    storeVibeEncoding(encoded, for: key)
                    if !item.hasMask && item.focusSeed == nil && item.infoExtractSeed == nil {
                        backfillManualVibeEncoding(
                            itemID: item.id,
                            encodedData: encoded,
                            model: baseParams.model,
                            informationExtracted: item.informationExtracted,
                            strength: item.strength,
                            sourceData: sourceData
                        )
                    }
                }
                resolved.append(
                    VibeReference(
                        encodedData: encoded,
                        strength: item.strength,
                        informationExtracted: item.informationExtracted
                    )
                )
            }
            return resolved
        }

        if baseParams.img2img != nil {
            return baseParams.vibeReferences
        }

        guard !recipeAttachments.isEmpty else {
            return baseParams.vibeReferences
        }
        guard !baseParams.model.isV5Family else {
            return []
        }

        var resolved: [VibeReference] = []
        resolved.reserveCapacity(recipeAttachments.count)
        let store = recipeImageFiles
        for attachment in recipeAttachments {
            if let preencodedFileName = attachment.preencodedFileName,
                !preencodedFileName.isEmpty,
                let preencoded = await Self.loadRecipePreencodedVibe(
                    fileName: preencodedFileName,
                    model: baseParams.model,
                    informationExtracted: attachment.informationExtracted,
                    isEncodingOnly: attachment.isEncodingOnly,
                    store: store
                )
            {
                vibeCacheHitCount += 1
                resolved.append(
                    VibeReference(
                        encodedData: preencoded.data,
                        strength: attachment.strength,
                        informationExtracted: preencoded.informationExtracted
                    )
                )
                continue
            }

            guard !attachment.isEncodingOnly, !attachment.imageFileName.isEmpty else {
                continue
            }

            let quantizedExtract = Int((min(max(attachment.informationExtracted, 0.0), 1.0) * 100).rounded())
            let lookupKey = RecipeVibeLookupKey(
                attachmentID: attachment.id,
                fileName: attachment.imageFileName,
                modelIdentifier: baseParams.model.rawIdentifier,
                quantizedInformationExtracted: quantizedExtract
            )
            if let cachedKey = recipeVibeKeyCache[lookupKey],
                let cachedEncoded = vibeEncodingCache[cachedKey]
            {
                vibeCacheHitCount += 1
                resolved.append(
                    VibeReference(
                        encodedData: cachedEncoded,
                        strength: attachment.strength,
                        informationExtracted: attachment.informationExtracted
                    )
                )
                continue
            }

            guard
                let loaded = await Self.loadRecipeVibeSource(
                    fileName: attachment.imageFileName,
                    model: baseParams.model,
                    informationExtracted: attachment.informationExtracted,
                    store: store
                )
            else {
                continue
            }
            storeRecipeVibeCacheKey(loaded.key, for: lookupKey)

            let encoded: Data
            if let cached = vibeEncodingCache[loaded.key] {
                vibeCacheHitCount += 1
                encoded = cached
            } else {
                let req = await Self.makeEncodeVibeRequest(
                    imageData: loaded.data,
                    model: baseParams.model,
                    informationExtracted: attachment.informationExtracted
                )
                encoded = try await service.encodeVibe(req)
                storeVibeEncoding(encoded, for: loaded.key)
                let fileName =
                    attachment.preencodedFileName
                    ?? Self.makeRecipeVibePreencodedFileName(for: attachment.id)
                if let saved = await Self.mergeAndSaveRecipePreencoding(
                    fileName: fileName,
                    encodedData: encoded,
                    model: baseParams.model,
                    informationExtracted: attachment.informationExtracted,
                    strength: attachment.strength,
                    sourceImageData: loaded.data,
                    displayName: attachment.displayName,
                    store: store
                ) {
                    onPersistRecipePreencoding(attachment.id, fileName, saved.modelKeys, saved.signatures)
                }
            }
            resolved.append(
                VibeReference(
                    encodedData: encoded,
                    strength: attachment.strength,
                    informationExtracted: attachment.informationExtracted
                )
            )
        }
        return resolved.isEmpty ? baseParams.vibeReferences : resolved
    }

    /// 检查本次生图生效的纯 `encoding`（无源图）Vibe 是否全部支持目标模型。
    func hasIncompatibleEncodingOnlyVibes(
        for model: NovelImageModel,
        baseParams: ImageGenerationParams,
        recipeAttachments: [StylePresetVibeAttachment]
    ) -> Bool {
        guard !model.isV5Family else { return false }

        if baseParams.directorReferences.contains(where: \.isEnabled) || referenceDraft.hasEnabledPreciseReferences {
            return false
        }

        if !referenceDraft.vibeItems.isEmpty {
            return referenceDraft.vibeItems.contains { item in
                item.isEncodingOnly && !item.supportsModel(model)
            }
        }

        if baseParams.img2img != nil {
            return false
        }

        return recipeAttachments.contains { attachment in
            attachment.isEncodingOnly && !attachment.supportsModel(model)
        }
    }

    /// 基于当前手动 Vibe 草稿组装可导出的官方 `.naiv4vibe` / `.naiv4vibebundle` 分享项（仅包含已有预编码的条目）。
    func makeManualVibeExportFiles(from items: [VibeSourceItem]) -> [VibeTransferFile] {
        items.compactMap { item in
            guard var file = item.preencodedFile else { return nil }
            if let stripped = file.strippedToEncodingOnly(thumbnailData: item.previewImageData) {
                file = stripped
            }
            if file.name == nil {
                file.name = item.displayName
            }
            var info = file.importInfo ?? VibeTransferFile.ImportInfo()
            info.strength = item.strength
            info.informationExtracted = item.informationExtracted
            file.importInfo = info
            return file
        }
    }

    static func makeRecipeVibePreencodedFileName(for id: UUID) -> String {
        "recipe-vibe-enc-\(id.uuidString.lowercased()).naiv4vibe"
    }

    private func backfillManualVibeEncoding(
        itemID: UUID,
        encodedData: Data,
        model: NovelImageModel,
        informationExtracted: Double,
        strength: Double,
        sourceData: Data
    ) {
        guard let targetIndex = referenceDraft.vibeItems.firstIndex(where: { $0.id == itemID }) else {
            return
        }

        var item = referenceDraft.vibeItems[targetIndex]
        if let existing = item.preencodedFile {
            item.preencodedFile = existing.mergingEncoding(
                encodedData,
                for: model,
                informationExtracted: informationExtracted,
                strength: strength,
                thumbnailData: item.previewImageData
            )
        } else {
            item.preencodedFile = VibeTransferFile.makePreencoded(
                encodedData: encodedData,
                model: model,
                informationExtracted: informationExtracted,
                strength: strength,
                sourceImageData: sourceData,
                thumbnailData: item.previewImageData,
                name: item.displayName
            )
        }
        referenceDraft.vibeItems[targetIndex] = item
    }

    private func storeRecipeVibeCacheKey(_ key: VibeEncodingCacheKey, for lookupKey: RecipeVibeLookupKey) {
        if recipeVibeKeyCache.count >= Self.maxRecipeVibeKeyCacheEntries {
            recipeVibeKeyCache.removeAll(keepingCapacity: true)
        }
        recipeVibeKeyCache[lookupKey] = key
    }

    private func storeVibeEncoding(_ encoded: Data, for key: VibeEncodingCacheKey) {
        if vibeEncodingCache[key] == nil {
            vibeEncodingCacheOrder.append(key)
        }
        vibeEncodingCache[key] = encoded
        while vibeEncodingCacheOrder.count > Self.maxVibeCacheEntries {
            let evicted = vibeEncodingCacheOrder.removeFirst()
            vibeEncodingCache.removeValue(forKey: evicted)
        }
    }

    @concurrent
    private static func buildManualVibeCacheKeys(
        items: [VibeSourceItem],
        model: NovelImageModel
    ) async -> [VibeEncodingCacheKey?] {
        items.map { item in
            item.encodingCacheKey(for: model)
        }
    }

    @concurrent
    private static func loadRecipePreencodedVibe(
        fileName: String,
        model: NovelImageModel,
        informationExtracted: Double,
        isEncodingOnly: Bool,
        store: any GalleryImageFileStore
    ) async -> (data: Data, informationExtracted: Double)? {
        guard let raw = try? store.loadImageData(fileName: fileName),
            let doc = try? VibeTransferDocument.decode(from: raw),
            let file = doc.files.first,
            let hit = file.resolveEncoding(for: model, preferredInformationExtracted: informationExtracted)
        else {
            return nil
        }
        if !isEncodingOnly && abs(hit.informationExtracted - informationExtracted) > 0.005 {
            return nil
        }
        return hit
    }

    @concurrent
    private static func mergeAndSaveRecipePreencoding(
        fileName: String,
        encodedData: Data,
        model: NovelImageModel,
        informationExtracted: Double,
        strength: Double,
        sourceImageData: Data,
        displayName: String?,
        store: any GalleryImageFileStore
    ) async -> (modelKeys: [String], signatures: [String])? {
        let thumbData = await ReferenceImageNormalizer.normalizePickedImageData(
            sourceImageData,
            maxPixelDimension: 256
        )
        let updatedFile: VibeTransferFile?
        if let existingRaw = try? store.loadImageData(fileName: fileName),
            let existingDoc = try? VibeTransferDocument.decode(from: existingRaw),
            let existingFile = existingDoc.files.first
        {
            updatedFile = existingFile.mergingEncoding(
                encodedData,
                for: model,
                informationExtracted: informationExtracted,
                strength: strength,
                thumbnailData: thumbData
            )
        } else {
            updatedFile = VibeTransferFile.makePreencoded(
                encodedData: encodedData,
                model: model,
                informationExtracted: informationExtracted,
                strength: strength,
                sourceImageData: sourceImageData,
                thumbnailData: thumbData,
                name: displayName
            )
        }
        guard let updatedFile else { return nil }
        do {
            let jsonData = try VibeTransferDocument.single(updatedFile).encode()
            try store.saveImageData(jsonData, fileName: fileName)
            return (updatedFile.supportedModelKeys, updatedFile.supportedEncodingSignatures)
        } catch {
            Log.storage.error("回填配方预编码 Vibe 文件失败: \(String(describing: error))")
            return nil
        }
    }

    @concurrent
    private static func loadRecipeVibeSource(
        fileName: String,
        model: NovelImageModel,
        informationExtracted: Double,
        store: any GalleryImageFileStore
    ) async -> (data: Data, key: VibeEncodingCacheKey)? {
        do {
            let data = try store.loadImageData(fileName: fileName)
            guard !data.isEmpty else { return nil }
            let key = VibeEncodingCacheKey(
                imageData: data,
                model: model,
                informationExtracted: informationExtracted
            )
            return (data, key)
        } catch {
            Log.storage.error("读取配方 Vibe 参考图失败: \(String(describing: error))")
            return nil
        }
    }

    @concurrent
    private static func makeEncodeVibeRequest(
        imageData: Data,
        model: NovelImageModel,
        informationExtracted: Double,
        maskData: Data? = nil,
        cropToMask: Bool? = nil,
        focusSeed: Int? = nil,
        infoExtractSeed: Int? = nil
    ) async -> EncodeVibeRequest {
        EncodeVibeRequest(
            imageData: imageData,
            model: model,
            informationExtracted: informationExtracted,
            maskData: maskData,
            cropToMask: cropToMask,
            focusSeed: focusSeed,
            infoExtractSeed: infoExtractSeed
        )
    }
}
