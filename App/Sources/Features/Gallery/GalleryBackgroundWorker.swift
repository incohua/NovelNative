import Foundation
import NovelCore

/// 图库搜索筛选使用的轻量不可变值快照（跨后台线程只读安全传输）。
nonisolated struct GallerySearchEntry: Sendable {
    let id: UUID
    let isFavorite: Bool
    let customTags: Set<String>
    let lowercasedCustomTags: [String]
    let stylePresetID: UUID?
    let lowercasedRecipeName: String?
    let lowercasedSearchBlob: String
    let rawPrompt: String

    @MainActor
    init(record: GalleryRecord) {
        self.id = record.id
        self.isFavorite = record.isFavorite
        self.customTags = Set(record.customTags)
        self.lowercasedCustomTags = record.customTags.map { $0.lowercased() }
        self.stylePresetID = record.stylePresetID
        let trimmedRecipeName = record.stylePresetName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lowercasedRecipeName = (trimmedRecipeName?.isEmpty == false) ? trimmedRecipeName?.lowercased() : nil
        self.lowercasedSearchBlob = "\(record.prompt)\n\(record.negativePrompt)\n\(record.modelIdentifier)".lowercased()
        self.rawPrompt = record.prompt
    }
}

/// 后台落盘完成后交给主线程批量入库 SwiftData 的图库记录准备载荷。
nonisolated struct PreparedGalleryIngest: Sendable {
    let recordID: UUID
    let createdAt: Date
    let fileName: String
    let formatRawValue: String
    let width: Int
    let height: Int
    let modelIdentifier: String
    let prompt: String
    let negativePrompt: String
    let stylePresetID: UUID?
    let stylePresetName: String?
    let snapshotData: Data
}

/// 图库纯后台检索筛选、原图批写入/清理与标签标准化无状态引擎。
nonisolated enum GalleryBackgroundWorker {
    @concurrent
    static func executeBackgroundFilter(
        entries: [GallerySearchEntry],
        query: String,
        cleanTagQuery: String,
        favoritesOnly: Bool,
        selectedTags: Set<String>,
        selectedRecipeID: UUID? = nil,
        hiddenRecipeIDs: Set<UUID> = [],
        catalogMatches: Set<String>
    ) async -> [UUID] {
        filterSearchEntries(
            entries,
            query: query,
            cleanTagQuery: cleanTagQuery,
            favoritesOnly: favoritesOnly,
            selectedTags: selectedTags,
            selectedRecipeID: selectedRecipeID,
            hiddenRecipeIDs: hiddenRecipeIDs,
            catalogMatches: catalogMatches
        )
    }

    static func filterSearchEntries(
        _ entries: [GallerySearchEntry],
        query: String,
        cleanTagQuery: String,
        favoritesOnly: Bool,
        selectedTags: Set<String>,
        selectedRecipeID: UUID? = nil,
        hiddenRecipeIDs: Set<UUID> = [],
        catalogMatches: Set<String>
    ) -> [UUID] {
        let lowercasedQuery = query.lowercased()
        let lowercasedTagQuery = cleanTagQuery.lowercased()
        var matched: [UUID] = []
        matched.reserveCapacity(entries.count)

        for entry in entries {
            if favoritesOnly && !entry.isFavorite {
                continue
            }
            if !selectedTags.isEmpty && !selectedTags.isSubset(of: entry.customTags) {
                continue
            }
            if let selectedRecipeID {
                guard entry.stylePresetID == selectedRecipeID, !hiddenRecipeIDs.contains(selectedRecipeID) else {
                    continue
                }
            }
            if lowercasedQuery.isEmpty {
                matched.append(entry.id)
                continue
            }
            if entry.lowercasedSearchBlob.contains(lowercasedQuery) {
                matched.append(entry.id)
                continue
            }
            if let lowercasedRecipeName = entry.lowercasedRecipeName,
                !(entry.stylePresetID.map { hiddenRecipeIDs.contains($0) } ?? false),
                lowercasedRecipeName.contains(lowercasedQuery)
            {
                matched.append(entry.id)
                continue
            }
            if !lowercasedTagQuery.isEmpty,
                entry.lowercasedCustomTags.contains(where: { $0.contains(lowercasedTagQuery) })
            {
                matched.append(entry.id)
                continue
            }
            if !catalogMatches.isEmpty {
                let tokens = normalizedPromptTokens(from: entry.rawPrompt)
                if !tokens.isDisjoint(with: catalogMatches) {
                    matched.append(entry.id)
                    continue
                }
            }
        }
        return matched
    }

    @concurrent
    static func prepareAndWriteDiskBatch(
        images: [GeneratedImage],
        recordIDs: [UUID],
        params: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String?,
        resolvedDimensions: [(width: Int, height: Int)]?,
        baseTimestamp: Date,
        store: ApplicationSupportImageFileStore
    ) async -> [PreparedGalleryIngest] {
        prepareAndWriteSyncBatch(
            images: images,
            recordIDs: recordIDs,
            params: params,
            stylePresetID: stylePresetID,
            stylePresetName: stylePresetName,
            stylePresetPrompt: stylePresetPrompt,
            resolvedDimensions: resolvedDimensions,
            baseTimestamp: baseTimestamp,
            store: store
        )
    }

    static func prepareAndWriteSyncBatch(
        images: [GeneratedImage],
        recordIDs: [UUID],
        params: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String?,
        resolvedDimensions: [(width: Int, height: Int)]?,
        baseTimestamp: Date,
        store: any GalleryImageFileStore
    ) -> [PreparedGalleryIngest] {
        let encoder = JSONEncoder()
        let trimmedRecipeName = stylePresetName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPresetID: UUID? = (trimmedRecipeName?.isEmpty == false) ? stylePresetID : nil
        let normalizedPresetName: String? = (normalizedPresetID != nil) ? trimmedRecipeName : nil
        var prepared: [PreparedGalleryIngest] = []
        prepared.reserveCapacity(images.count)

        for (offset, image) in images.enumerated() {
            let recordID = recordIDs.indices.contains(offset) ? recordIDs[offset] : UUID()
            let resolvedFormat = image.format ?? params.outputFormat
            let ext: String
            switch resolvedFormat {
            case .webp:
                ext = "webp"
            case .jpeg:
                ext = "jpg"
            case .png:
                ext = "png"
            }
            let fileName = "\(recordID.uuidString).\(ext)"

            do {
                try store.saveImageData(image.data, fileName: fileName)
            } catch {
                Log.storage.error("写入图库原图文件失败: \(String(describing: error))")
                continue
            }

            let dims: (width: Int, height: Int)
            if let resolvedDimensions, resolvedDimensions.indices.contains(offset) {
                dims = resolvedDimensions[offset]
            } else {
                dims = DataImageView.pixelDimensions(from: image.data) ?? params.resolution.dimensions
            }

            let snapshot = GalleryGenerationSnapshot(
                params: params,
                actualSeed: image.seed,
                stylePresetID: normalizedPresetID,
                stylePresetName: normalizedPresetName,
                stylePresetPrompt: stylePresetPrompt
            )
            let snapshotData = (try? encoder.encode(snapshot)) ?? Data()
            let recordDate = baseTimestamp.addingTimeInterval(Double(offset) * 0.001)

            prepared.append(
                PreparedGalleryIngest(
                    recordID: recordID,
                    createdAt: recordDate,
                    fileName: fileName,
                    formatRawValue: resolvedFormat.rawValue,
                    width: dims.width,
                    height: dims.height,
                    modelIdentifier: snapshot.model.rawIdentifier,
                    prompt: params.prompt,
                    negativePrompt: params.negativePrompt,
                    stylePresetID: normalizedPresetID,
                    stylePresetName: normalizedPresetName,
                    snapshotData: snapshotData
                )
            )
        }
        return prepared
    }

    @concurrent
    static func deleteFilesOnDisk(fileNames: [String], store: ApplicationSupportImageFileStore) async {
        for fileName in fileNames {
            do {
                try store.deleteImage(fileName: fileName)
            } catch {
                Log.storage.error("后台删除图库原图文件失败: \(String(describing: error))")
            }
        }
    }

    @concurrent
    static func removeAllFilesOnDisk(store: ApplicationSupportImageFileStore) async {
        do {
            try store.removeAllImages()
        } catch {
            Log.storage.error("后台清空图库磁盘文件失败: \(String(describing: error))")
        }
    }

    static func normalizeTagName(_ raw: String) -> String {
        raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedPromptTokens(from prompt: String) -> Set<String> {
        let separators = CharacterSet(charactersIn: ",，、\n")
        return Set(
            prompt
                .components(separatedBy: separators)
                .map { GRDBTagCatalogRepository.normalizeCanonicalTag($0) }
                .filter { !$0.isEmpty }
        )
    }
}
