import Foundation
import NovelCore
import Observation
import SwiftData

@MainActor
@Observable
final class GalleryModel {
    private(set) var records: [GalleryRecord] = []
    private(set) var filteredRecords: [GalleryRecord] = []
    private(set) var filteredItems: [GalleryItem] = []
    private(set) var allCustomTags: [String] = []
    private(set) var customTagCounts: [String: Int] = [:]
    private(set) var hasLoaded = false
    private(set) var gridStructureVersion: UInt64 = 0
    private(set) var gridContentMutationVersion: UInt64 = 0
    private(set) var lastMutatedItemIDs: Set<UUID> = []

    var gridZoomLevel: GalleryGridZoomLevel = .standard
    var selectedFilter: GalleryFilter = .all {
        didSet {
            if selectedFilter != oldValue {
                rebuildFilteredViewState()
            }
        }
    }
    var selectedCustomTags: Set<String> = [] {
        didSet {
            if selectedCustomTags != oldValue {
                rebuildFilteredViewState()
            }
        }
    }
    var selectedRecipeFilter: GalleryRecipeFilter? {
        didSet {
            if selectedRecipeFilter != oldValue {
                rebuildFilteredViewState()
            }
        }
    }
    private(set) var temporarilyHiddenRecipeIDs: Set<UUID> = []
    var searchText = "" {
        didSet {
            if searchText != oldValue {
                handleSearchTextChanged()
            }
        }
    }
    var isSelecting = false
    var selectedIDs: Set<UUID> = []
    var isViewerPresented = false
    var viewerRecordID: UUID?
    var activeMetadataRecord: GalleryRecord?
    var activeTagEditorRecord: GalleryRecord?
    private(set) var copiedTags: [String] = []
    private(set) var recentCustomTags: [String] = []
    private(set) var matchedCatalogEnglishTags: Set<String> = []
    private(set) var isSavingPhotos = false
    private(set) var photoSaveSuccessFeedbackCount = 0
    private(set) var photoSaveErrorFeedbackCount = 0
    private(set) var errorMessage: String?
    private(set) var pendingDeletion: GalleryUndoDeletion?

    let modelContainer: ModelContainer
    let imageFiles: any GalleryImageFileStore
    let tagCatalog: any TagCatalogQuerying
    let displayPreferences: GalleryDisplayPreferences
    var searchDebounceDuration: Duration = .milliseconds(120)
    @ObservationIgnored var onStorageMutated: (() -> Void)?

    private let userDefaults: UserDefaults?
    private var standaloneCustomTags: Set<String> = []
    private var recordsByID: [UUID: GalleryRecord] = [:]
    private var searchEntriesByID: [UUID: GallerySearchEntry] = [:]
    private var filteredItemIndexByID: [UUID: Int] = [:]
    private var searchTask: Task<Void, Never>?
    private var searchGeneration: UInt64 = 0
    private var clearGeneration: UInt64 = 0
    @ObservationIgnored internal private(set) var pendingDiskOperationCount = 0
    private var deferredSaveTask: Task<Void, Never>?
    private var pendingDeletionCommitTask: Task<Void, Never>?
    private var pendingRollbackFileNames: [String] = []
    private var pendingDeferredInsertedRecords: [GalleryRecord] = []
    /// 记录在异步写盘入库完成前已被用户从生图灯箱删除的 `galleryRecordID`，防止落盘后在图库中“复活”。
    private var cancelledPendingIngestIDs: Set<UUID> = []

    private static let standaloneTagsDefaultsKey = "gallery.standaloneCustomTags"
    static let recentTagsDefaultsKey = "gallery.recentCustomTags"
    static let recentTagsLimit = 50

    private var modelContext: ModelContext {
        modelContainer.mainContext
    }

    init(
        modelContainer: ModelContainer,
        imageFiles: any GalleryImageFileStore,
        tagCatalog: any TagCatalogQuerying,
        userDefaults: UserDefaults?
    ) {
        self.modelContainer = modelContainer
        self.imageFiles = imageFiles
        self.tagCatalog = tagCatalog
        self.userDefaults = userDefaults
        self.displayPreferences = GalleryDisplayPreferences(userDefaults: userDefaults)
        self.standaloneCustomTags = Self.loadStandaloneCustomTags(from: userDefaults)
        self.recentCustomTags = Array(
            (userDefaults?.stringArray(forKey: Self.recentTagsDefaultsKey) ?? []).prefix(Self.recentTagsLimit)
        )
        if !self.standaloneCustomTags.isEmpty {
            rebuildTagStats()
        }
    }

    func record(for id: UUID) -> GalleryRecord? {
        recordsByID[id]
    }

    func filteredRecords(searchQuery: String) -> [GalleryRecord] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTagQuery = Self.normalizeTagName(query)
        let currentQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeCatalogMatches = (query == currentQuery) ? matchedCatalogEnglishTags : []
        let matchedIDs = Self.filterSearchEntries(
            orderedSearchEntries(),
            query: query,
            cleanTagQuery: cleanTagQuery,
            favoritesOnly: selectedFilter == .favorites,
            selectedTags: selectedCustomTags,
            selectedRecipeID: selectedRecipeFilter?.id,
            hiddenRecipeIDs: temporarilyHiddenRecipeIDs,
            catalogMatches: activeCatalogMatches
        )
        return orderedForDisplay(matchedIDs.compactMap { recordsByID[$0] })
    }

    var activeViewerRecord: GalleryRecord? {
        guard let viewerRecordID else { return nil }
        return recordsByID[viewerRecordID]
    }

    var areAllFilteredSelected: Bool {
        areAllSelected(in: filteredRecords)
    }

    func areAllSelected(in visibleRecords: [GalleryRecord]) -> Bool {
        !visibleRecords.isEmpty && visibleRecords.allSatisfy { selectedIDs.contains($0.id) }
    }

    func areAllSelected(in visibleItems: [GalleryItem]) -> Bool {
        !visibleItems.isEmpty && visibleItems.allSatisfy { selectedIDs.contains($0.id) }
    }

    var allSelectedAreFavorited: Bool {
        guard !selectedIDs.isEmpty else { return false }
        var foundAny = false
        for id in selectedIDs {
            guard let record = recordsByID[id] else { continue }
            foundAny = true
            if !record.isFavorite {
                return false
            }
        }
        return foundAny
    }

    /// 首次进入图库时按需加载，避免冷启动首帧前在主线程执行全量 fetch。
    func loadIfNeeded() {
        guard !hasLoaded else { return }
        load()
    }

    func load() {
        let signpostState = PerformanceSignposter.beginGalleryLoad()
        var descriptor = FetchDescriptor<GalleryRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.includePendingChanges = true
        // 显式排除 snapshotData，避免列表与搜索全量把几 KB JSON 快照拖进内存；仅在 decodedSnapshot 按需单行 fault。
        descriptor.propertiesToFetch = [
            \.id,
            \.createdAt,
            \.fileName,
            \.formatRawValue,
            \.width,
            \.height,
            \.modelIdentifier,
            \.prompt,
            \.negativePrompt,
            \.isFavorite,
            \.customTags,
            \.stylePresetID,
            \.stylePresetName,
        ]
        do {
            records = try modelContext.fetch(descriptor)
        } catch {
            Log.storage.error("读取图库记录失败: \(String(describing: error))")
            records = []
        }
        hasLoaded = true
        rebuildRecordIndices()
        if let userDefaults {
            standaloneCustomTags = Self.loadStandaloneCustomTags(from: userDefaults)
        }
        rebuildTagStats()
        rebuildFilteredViewState()
        PerformanceSignposter.endGalleryLoad(signpostState, recordCount: records.count)
    }

    func createCustomTag(_ rawTag: String) {
        let normalized = Self.normalizeTagName(rawTag)
        guard !normalized.isEmpty else { return }
        guard !allCustomTags.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) else {
            return
        }
        standaloneCustomTags.insert(normalized)
        persistStandaloneCustomTags()
        recordRecentTag(normalized)
        customTagCounts[normalized] = 0
        insertTagSorted(normalized)
    }

    @discardableResult
    func ingestGeneratedImages(
        _ images: [GeneratedImage],
        params: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String? = nil,
        resolvedDimensions: [(width: Int, height: Int)]? = nil
    ) -> [UUID] {
        guard !images.isEmpty else { return [] }
        let recordIDs = images.map { $0.galleryRecordID ?? UUID() }

        if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
            let baseTimestamp = Date.now
            let generation = clearGeneration
            pendingDiskOperationCount += 1
            Task { [weak self] in
                defer {
                    if let self {
                        self.pendingDiskOperationCount = max(0, self.pendingDiskOperationCount - 1)
                    }
                }
                let prepared = await Self.prepareAndWriteDiskBatch(
                    images: images,
                    recordIDs: recordIDs,
                    params: params,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    stylePresetPrompt: stylePresetPrompt,
                    resolvedDimensions: resolvedDimensions,
                    baseTimestamp: baseTimestamp,
                    store: diskStore
                )
                guard !prepared.isEmpty else { return }
                guard let self, self.clearGeneration == generation else {
                    await Self.deleteFilesOnDisk(fileNames: prepared.map(\.fileName), store: diskStore)
                    self?.onStorageMutated?()
                    return
                }
                let cancelled = prepared.filter { self.cancelledPendingIngestIDs.contains($0.recordID) }
                let surviving = prepared.filter { !self.cancelledPendingIngestIDs.contains($0.recordID) }
                if !cancelled.isEmpty {
                    for item in cancelled {
                        self.cancelledPendingIngestIDs.remove(item.recordID)
                    }
                    await Self.deleteFilesOnDisk(fileNames: cancelled.map(\.fileName), store: diskStore)
                }
                guard !surviving.isEmpty else {
                    self.onStorageMutated?()
                    return
                }
                self.commitPreparedIngest(surviving, deferSave: true)
                self.onStorageMutated?()
            }
            return recordIDs
        }

        let prepared = Self.prepareAndWriteSyncBatch(
            images: images,
            recordIDs: recordIDs,
            params: params,
            stylePresetID: stylePresetID,
            stylePresetName: stylePresetName,
            stylePresetPrompt: stylePresetPrompt,
            resolvedDimensions: resolvedDimensions,
            baseTimestamp: Date.now,
            store: imageFiles
        )
        guard !prepared.isEmpty else { return [] }
        let saved = commitPreparedIngest(prepared, deferSave: false)
        if saved {
            onStorageMutated?()
        }
        return saved ? prepared.map(\.recordID) : []
    }

    /// 标记尚未完成异步落盘的生成图 ID 为已取消，避免用户在灯箱删图后因后台落盘完成而在图库中复活。
    func cancelPendingIngest(recordID: UUID) {
        if recordsByID[recordID] != nil {
            deleteRecordsWithUndo(ids: [recordID])
            return
        }
        cancelledPendingIngestIDs.insert(recordID)
    }

    /// 撤销尚未落盘的生成图取消标记；若落盘已被丢弃则返回 `false`，由调用方按需重新入库。
    func uncancelPendingIngest(recordID: UUID) -> Bool {
        cancelledPendingIngestIDs.remove(recordID) != nil
    }

    /// 将图库图片经本地 Core ML 放大后的结果作为新图入库（保留原图元数据、参数快照与标签，绝不覆盖原图）。
    @discardableResult
    func ingestLocalUpscaledImage(
        _ output: LocalUpscaleOutput,
        sourceRecord: GalleryRecord
    ) -> UUID {
        let newID = UUID()
        let createdAt = Date.now
        let modelIdentifier = sourceRecord.modelIdentifier
        let prompt = sourceRecord.prompt
        let negativePrompt = sourceRecord.negativePrompt
        let stylePresetID = sourceRecord.stylePresetID
        let stylePresetName = sourceRecord.stylePresetName
        let snapshotData = sourceRecord.snapshotData
        let inheritedTags = sourceRecord.customTags

        if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
            let generation = clearGeneration
            pendingDiskOperationCount += 1
            Task { [weak self] in
                defer {
                    if let self {
                        self.pendingDiskOperationCount = max(0, self.pendingDiskOperationCount - 1)
                    }
                }
                guard
                    let fileName = await Self.writeUpscaledImageToDisk(
                        data: output.imageData,
                        id: newID,
                        format: output.format,
                        store: diskStore
                    )
                else {
                    return
                }
                guard let self, self.clearGeneration == generation else {
                    await Self.deleteFilesOnDisk(fileNames: [fileName], store: diskStore)
                    self?.onStorageMutated?()
                    return
                }
                let item = PreparedGalleryIngest(
                    recordID: newID,
                    createdAt: createdAt,
                    fileName: fileName,
                    formatRawValue: output.format.rawValue,
                    width: output.width,
                    height: output.height,
                    modelIdentifier: modelIdentifier,
                    prompt: prompt,
                    negativePrompt: negativePrompt,
                    stylePresetID: stylePresetID,
                    stylePresetName: stylePresetName,
                    snapshotData: snapshotData
                )
                if self.commitPreparedIngest([item], deferSave: true) {
                    if !inheritedTags.isEmpty {
                        self.addBatchTags(inheritedTags, to: [newID])
                    } else {
                        self.saveContext()
                    }
                    self.onStorageMutated?()
                }
            }
            return newID
        }

        do {
            let fileName = "\(newID.uuidString).\(output.format.rawValue)"
            _ = try imageFiles.saveImageData(output.imageData, fileName: fileName)
            let item = PreparedGalleryIngest(
                recordID: newID,
                createdAt: createdAt,
                fileName: fileName,
                formatRawValue: output.format.rawValue,
                width: output.width,
                height: output.height,
                modelIdentifier: modelIdentifier,
                prompt: prompt,
                negativePrompt: negativePrompt,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                snapshotData: snapshotData
            )
            if commitPreparedIngest([item], deferSave: true) {
                if !inheritedTags.isEmpty {
                    addBatchTags(inheritedTags, to: [newID])
                } else {
                    saveContext()
                }
                onStorageMutated?()
            }
        } catch {
            Log.storage.error("写入本地放大图库文件失败: \(String(describing: error))")
        }
        return newID
    }

    @concurrent
    private static func writeUpscaledImageToDisk(
        data: Data,
        id: UUID,
        format: ImageOutputFormat,
        store: ApplicationSupportImageFileStore
    ) async -> String? {
        do {
            let fileName = "\(id.uuidString).\(format.rawValue)"
            _ = try store.saveImageData(data, fileName: fileName)
            return fileName
        } catch {
            Log.storage.error("后台写入本地放大图库文件失败: \(String(describing: error))")
            return nil
        }
    }

    /// 异步入库接口：在后台完成原图写盘、尺寸解析与快照编码，再回主线程提交 SwiftData 并等待落盘完成。
    @discardableResult
    func ingestGeneratedImagesAsync(
        _ images: [GeneratedImage],
        params: ImageGenerationParams,
        stylePresetID: UUID? = nil,
        stylePresetName: String? = nil,
        stylePresetPrompt: String? = nil,
        resolvedDimensions: [(width: Int, height: Int)]? = nil
    ) async -> [UUID] {
        guard !images.isEmpty else { return [] }
        let recordIDs = images.map { $0.galleryRecordID ?? UUID() }
        let generation = clearGeneration
        let prepared: [PreparedGalleryIngest]
        if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
            prepared = await Self.prepareAndWriteDiskBatch(
                images: images,
                recordIDs: recordIDs,
                params: params,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                stylePresetPrompt: stylePresetPrompt,
                resolvedDimensions: resolvedDimensions,
                baseTimestamp: Date.now,
                store: diskStore
            )
            guard !prepared.isEmpty else { return [] }
            guard clearGeneration == generation else {
                await Self.deleteFilesOnDisk(fileNames: prepared.map(\.fileName), store: diskStore)
                onStorageMutated?()
                return []
            }
        } else {
            prepared = Self.prepareAndWriteSyncBatch(
                images: images,
                recordIDs: recordIDs,
                params: params,
                stylePresetID: stylePresetID,
                stylePresetName: stylePresetName,
                stylePresetPrompt: stylePresetPrompt,
                resolvedDimensions: resolvedDimensions,
                baseTimestamp: Date.now,
                store: imageFiles
            )
            guard !prepared.isEmpty else { return [] }
            guard clearGeneration == generation else {
                for item in prepared {
                    try? imageFiles.deleteImage(fileName: item.fileName)
                }
                return []
            }
        }
        let saved = commitPreparedIngest(prepared, deferSave: false)
        if saved {
            onStorageMutated?()
        }
        return saved ? prepared.map(\.recordID) : []
    }

    func openViewer(for record: GalleryRecord) {
        viewerRecordID = record.id
        isViewerPresented = true
    }

    func closeViewer() {
        isViewerPresented = false
    }

    func enterSelectionMode() {
        selectedIDs.removeAll()
        isSelecting = true
    }

    func exitSelectionMode() {
        selectedIDs.removeAll()
        isSelecting = false
    }

    func toggleSelection(for recordID: UUID) {
        if selectedIDs.contains(recordID) {
            selectedIDs.remove(recordID)
        } else {
            selectedIDs.insert(recordID)
        }
    }

    func setGridZoomLevel(_ level: GalleryGridZoomLevel) {
        guard gridZoomLevel != level else { return }
        gridZoomLevel = level
    }

    /// 切换时间排序方向：持久化偏好后把已有展示列表整体反转一次（不重新读库、不重新过滤）。
    func setSortOrder(_ order: GallerySortOrder) {
        guard displayPreferences.sortOrder != order else { return }
        displayPreferences.setSortOrder(order)
        filteredRecords.reverse()
        filteredItems.reverse()
        rebuildVisibleLocationIndices()
        gridStructureVersion &+= 1
        lastMutatedItemIDs = []
    }

    func setGridStyle(_ style: GalleryGridStyle) {
        displayPreferences.setGridStyle(style)
    }

    /// 按当前展示顺序对拖拽连续闭区间 `[min(anchor, current)...max(anchor, current)]` 应用批量勾选或取消勾选；
    /// 始终基于拖拽起始快照 `baselineSelection` 重算，回拉时干净收缩且保留区间外的原有勾选状态。
    @discardableResult
    func applySelectionRange(
        from anchorID: UUID,
        to currentID: UUID,
        baselineSelection: Set<UUID>,
        selecting shouldSelect: Bool
    ) -> Bool {
        guard
            let anchorIndex = filteredItemIndexByID[anchorID],
            let currentIndex = filteredItemIndexByID[currentID],
            filteredItems.indices.contains(anchorIndex),
            filteredItems.indices.contains(currentIndex)
        else {
            return false
        }
        let lower = min(anchorIndex, currentIndex)
        let upper = max(anchorIndex, currentIndex)
        var updated = baselineSelection
        if shouldSelect {
            for index in lower...upper {
                updated.insert(filteredItems[index].id)
            }
        } else {
            for index in lower...upper {
                updated.remove(filteredItems[index].id)
            }
        }
        guard updated != selectedIDs else { return false }
        selectedIDs = updated
        return true
    }

    @discardableResult
    func applySelectionRange(
        in orderedIDs: [UUID],
        from anchorID: UUID,
        to currentID: UUID,
        baselineSelection: Set<UUID>,
        selecting shouldSelect: Bool
    ) -> Bool {
        guard
            let anchorIndex = orderedIDs.firstIndex(of: anchorID),
            let currentIndex = orderedIDs.firstIndex(of: currentID)
        else {
            return false
        }
        let lower = min(anchorIndex, currentIndex)
        let upper = max(anchorIndex, currentIndex)
        var updated = baselineSelection
        if shouldSelect {
            updated.formUnion(orderedIDs[lower...upper])
        } else {
            updated.subtract(orderedIDs[lower...upper])
        }
        guard updated != selectedIDs else { return false }
        selectedIDs = updated
        return true
    }

    func toggleSelectAllFiltered() {
        toggleSelectAll(in: filteredRecords)
    }

    func toggleSelectAll(in visibleRecords: [GalleryRecord]) {
        let visibleIDs = Set(visibleRecords.map(\.id))
        guard !visibleIDs.isEmpty else { return }
        if visibleIDs.isSubset(of: selectedIDs) {
            selectedIDs.subtract(visibleIDs)
        } else {
            selectedIDs.formUnion(visibleIDs)
        }
    }

    func toggleSelectAll(in visibleItems: [GalleryItem]) {
        let visibleIDs = Set(visibleItems.map(\.id))
        guard !visibleIDs.isEmpty else { return }
        if visibleIDs.isSubset(of: selectedIDs) {
            selectedIDs.subtract(visibleIDs)
        } else {
            selectedIDs.formUnion(visibleIDs)
        }
    }

    func toggleFavorite(_ record: GalleryRecord) {
        record.isFavorite.toggle()
        updateSearchEntry(for: record)
        saveContext()
        applyIncrementalRecordMutations(for: [record.id])
    }

    func toggleFavorite(id: UUID) {
        guard let record = recordsByID[id] else { return }
        toggleFavorite(record)
    }

    /// 标签筛选行的展示顺序：仍存在的最近使用标签在前，其余沿用 `allCustomTags` 的本地化字母序。
    var filterStripTags: [String] {
        let existing = Set(allCustomTags)
        let recent = recentCustomTags.filter { existing.contains($0) }
        let recentSet = Set(recent)
        return recent + allCustomTags.filter { !recentSet.contains($0) }
    }

    func customTagCount(for tag: String) -> Int {
        customTagCounts[tag, default: 0]
    }

    func tagSummaries(for targetIDs: Set<UUID>, matching filterQuery: String = "") -> [GalleryTagSummary] {
        let targetRecords = targetIDs.compactMap { recordsByID[$0] }
        let targetCount = targetRecords.count
        var targetCounts: [String: Int] = [:]
        for record in targetRecords {
            for tag in record.customTags where !tag.isEmpty {
                targetCounts[tag, default: 0] += 1
            }
        }

        let normalizedFilter = Self.normalizeTagName(filterQuery)
        let recentIndexMap = Dictionary(
            uniqueKeysWithValues: recentCustomTags.enumerated().map { ($0.element, $0.offset) }
        )

        let items = customTagCounts.compactMap { tag, totalCount -> GalleryTagSummary? in
            if !normalizedFilter.isEmpty && !tag.localizedStandardContains(normalizedFilter) {
                return nil
            }
            let matched = targetCounts[tag, default: 0]
            let state: GalleryTagSelectionState
            if targetCount == 0 || matched == 0 {
                state = .none
            } else if matched == targetCount {
                state = .all
            } else {
                state = .partial
            }
            return GalleryTagSummary(name: tag, totalCount: totalCount, selectionState: state)
        }

        return items.sorted { lhs, rhs in
            let lhsRank = Self.stateSortRank(lhs.selectionState)
            let rhsRank = Self.stateSortRank(rhs.selectionState)
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            let lhsRecent = recentIndexMap[lhs.name] ?? Int.max
            let rhsRecent = recentIndexMap[rhs.name] ?? Int.max
            if lhsRecent != rhsRecent {
                return lhsRecent < rhsRecent
            }
            if lhs.totalCount != rhs.totalCount {
                return lhs.totalCount > rhs.totalCount
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func addCustomTag(_ rawTag: String, to record: GalleryRecord) {
        addBatchTag(rawTag, to: [record.id])
    }

    func removeCustomTag(_ tag: String, from record: GalleryRecord) {
        removeBatchTag(tag, from: [record.id])
    }

    func addBatchTag(_ rawTag: String, to targetIDs: Set<UUID>) {
        addBatchTags([rawTag], to: targetIDs)
    }

    /// 一次性为目标作品追加多个标签并合并为单次 `saveContext()` 与单次增量刷新，避免循环重复落盘。
    func addBatchTags(_ rawTags: [String], to targetIDs: Set<UUID>) {
        guard !rawTags.isEmpty, !targetIDs.isEmpty else { return }
        var normalizedTags: [String] = []
        var seenLowercased: Set<String> = []
        for rawTag in rawTags {
            let normalized = Self.normalizeTagName(rawTag)
            guard !normalized.isEmpty else { continue }
            let key = normalized.lowercased()
            if seenLowercased.insert(key).inserted {
                normalizedTags.append(normalized)
            }
        }
        guard !normalizedTags.isEmpty else { return }

        var mutatedIDs: Set<UUID> = []
        var addedTagCounts: [String: Int] = [:]
        for id in targetIDs {
            guard let record = recordsByID[id] else { continue }
            var didMutateRecord = false
            for normalized in normalizedTags {
                if !record.customTags.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                    record.customTags.append(normalized)
                    didMutateRecord = true
                    addedTagCounts[normalized, default: 0] += 1
                }
            }
            if didMutateRecord {
                updateSearchEntry(for: record)
                mutatedIDs.insert(id)
            }
        }
        for normalized in normalizedTags {
            recordRecentTag(normalized)
        }
        if !mutatedIDs.isEmpty {
            saveContext()
            applyIncrementalTagCounts(added: addedTagCounts, removed: [:])
            applyIncrementalRecordMutations(for: mutatedIDs)
        }
    }

    func removeBatchTag(_ tag: String, from targetIDs: Set<UUID>) {
        guard !targetIDs.isEmpty else { return }
        var mutatedIDs: Set<UUID> = []
        var removedTagCounts: [String: Int] = [:]
        for id in targetIDs {
            guard let record = recordsByID[id] else { continue }
            var removedFromRecord: [String] = []
            record.customTags.removeAll { existing in
                if existing.caseInsensitiveCompare(tag) == .orderedSame {
                    removedFromRecord.append(existing)
                    return true
                }
                return false
            }
            if !removedFromRecord.isEmpty {
                for removed in removedFromRecord where !removed.isEmpty {
                    removedTagCounts[removed, default: 0] += 1
                }
                updateSearchEntry(for: record)
                mutatedIDs.insert(id)
            }
        }
        if !mutatedIDs.isEmpty {
            saveContext()
            applyIncrementalTagCounts(added: [:], removed: removedTagCounts)
            applyIncrementalRecordMutations(for: mutatedIDs)
            pruneSelectedCustomTags()
        }
    }

    /// 三态非破坏性切换：`.none` / `.partial` 均向缺失项补齐为 `.all`；仅 `.all` 时从全部选中项移除。
    func toggleBatchTag(_ rawTag: String, for targetIDs: Set<UUID>) {
        let normalized = Self.normalizeTagName(rawTag)
        guard !normalized.isEmpty, !targetIDs.isEmpty else { return }

        let targets = targetIDs.compactMap { recordsByID[$0] }
        guard !targets.isEmpty else { return }

        let allHaveTag = targets.allSatisfy { record in
            record.customTags.contains { $0.caseInsensitiveCompare(normalized) == .orderedSame }
        }
        if allHaveTag {
            removeBatchTag(normalized, from: targetIDs)
        } else {
            addBatchTag(normalized, to: targetIDs)
        }
    }

    func copyTags(from record: GalleryRecord) {
        copiedTags = record.customTags
    }

    func copyTags(from item: GalleryItem) {
        copiedTags = item.customTags
    }

    func pasteCopiedTags(to targetIDs: Set<UUID>) {
        guard !copiedTags.isEmpty, !targetIDs.isEmpty else { return }
        var mutatedIDs: Set<UUID> = []
        var addedTagCounts: [String: Int] = [:]
        for id in targetIDs {
            guard let record = recordsByID[id] else { continue }
            var recordChanged = false
            for tag in copiedTags {
                if !record.customTags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                    record.customTags.append(tag)
                    if !tag.isEmpty {
                        addedTagCounts[tag, default: 0] += 1
                    }
                    recordChanged = true
                }
            }
            if recordChanged {
                updateSearchEntry(for: record)
                mutatedIDs.insert(id)
            }
        }
        for tag in copiedTags.reversed() {
            recordRecentTag(tag)
        }
        if !mutatedIDs.isEmpty {
            saveContext()
            applyIncrementalTagCounts(added: addedTagCounts, removed: [:])
            applyIncrementalRecordMutations(for: mutatedIDs)
        }
    }

    /// 全局重命名标签；若新名称已存在，自动合并并去重。
    func renameOrMergeCustomTag(from oldName: String, to rawNewName: String) {
        let normalizedNewName = Self.normalizeTagName(rawNewName)
        guard !normalizedNewName.isEmpty, normalizedNewName != oldName else { return }

        // 若目标名称与除 oldName 外的已有标签仅大小写不同，归并到已有规范名，避免分裂出双份标签
        let newName =
            allCustomTags.first {
                $0 != oldName && $0.caseInsensitiveCompare(normalizedNewName) == .orderedSame
            } ?? normalizedNewName

        var recordsMutated = false
        for record in records {
            guard let oldIndex = record.customTags.firstIndex(of: oldName) else { continue }
            let alreadyHasNew = record.customTags.contains {
                $0 != oldName && $0.caseInsensitiveCompare(newName) == .orderedSame
            }
            if alreadyHasNew {
                record.customTags.remove(at: oldIndex)
            } else {
                record.customTags[oldIndex] = newName
            }
            updateSearchEntry(for: record)
            recordsMutated = true
        }

        var standaloneMutated = false
        let matchingStandalone = standaloneCustomTags.filter {
            $0.caseInsensitiveCompare(oldName) == .orderedSame
        }
        if !matchingStandalone.isEmpty {
            for existing in matchingStandalone {
                standaloneCustomTags.remove(existing)
            }
            let alreadyHasNewStandalone = standaloneCustomTags.contains {
                $0.caseInsensitiveCompare(newName) == .orderedSame
            }
            if !alreadyHasNewStandalone {
                standaloneCustomTags.insert(newName)
            }
            persistStandaloneCustomTags()
            standaloneMutated = true
        }

        guard recordsMutated || standaloneMutated else { return }

        if selectedCustomTags.contains(oldName) {
            var updatedSelection = selectedCustomTags
            updatedSelection.remove(oldName)
            updatedSelection.insert(newName)
            selectedCustomTags = updatedSelection
        }
        forgetRecentTag(oldName)
        recordRecentTag(newName)

        if recordsMutated {
            saveContext()
        }
        rebuildTagStats()
        rebuildFilteredViewState()
        pruneSelectedCustomTags()
    }

    func deleteCustomTagGlobally(_ tag: String) {
        var recordsMutated = false
        for record in records {
            let before = record.customTags.count
            record.customTags.removeAll { $0 == tag }
            if record.customTags.count != before {
                updateSearchEntry(for: record)
                recordsMutated = true
            }
        }
        var standaloneMutated = false
        let matchingStandalone = standaloneCustomTags.filter {
            $0.caseInsensitiveCompare(tag) == .orderedSame
        }
        if !matchingStandalone.isEmpty {
            for existing in matchingStandalone {
                standaloneCustomTags.remove(existing)
            }
            persistStandaloneCustomTags()
            standaloneMutated = true
        }
        selectedCustomTags.remove(tag)
        forgetRecentTag(tag)
        copiedTags.removeAll { $0 == tag }
        if recordsMutated {
            saveContext()
        }
        if recordsMutated || standaloneMutated {
            rebuildTagStats()
            rebuildFilteredViewState()
        }
    }

    func toggleCustomTagFilter(_ tag: String) {
        if selectedCustomTags.contains(tag) {
            selectedCustomTags.remove(tag)
        } else {
            selectedCustomTags.insert(tag)
        }
    }

    func clearCustomTagFilters() {
        selectedCustomTags.removeAll()
    }

    /// 选中某个画风配方作为图库索引条件（切回全部范围并清空其余过滤项，直观展示该配方产出的全部作品）。
    func selectRecipeFilter(_ filter: GalleryRecipeFilter) {
        guard !temporarilyHiddenRecipeIDs.contains(filter.id) else { return }
        let trimmed = filter.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if selectedFilter != .all {
            selectedFilter = .all
        }
        if !selectedCustomTags.isEmpty {
            selectedCustomTags.removeAll()
        }
        if !searchText.isEmpty {
            searchText = ""
        }
        selectedRecipeFilter = GalleryRecipeFilter(id: filter.id, name: trimmed)
    }

    func clearRecipeFilter() {
        selectedRecipeFilter = nil
    }

    /// 计算作品当前应展示的画风配方归属（若配方处于待撤销删除状态则立即隐藏）。
    func effectiveRecipeAttribution(
        for record: GalleryRecord,
        snapshot: GalleryGenerationSnapshot? = nil
    ) -> GalleryRecipeFilter? {
        guard let presetID = record.stylePresetID ?? snapshot?.stylePresetID,
            !temporarilyHiddenRecipeIDs.contains(presetID)
        else {
            return nil
        }
        let rawName = record.stylePresetName ?? snapshot?.stylePresetName
        guard let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else {
            return nil
        }
        return GalleryRecipeFilter(id: presetID, name: trimmed)
    }

    func recipeCount(for presetID: UUID) -> Int {
        guard !temporarilyHiddenRecipeIDs.contains(presetID) else { return 0 }
        var count = 0
        for record in records where record.stylePresetID == presetID {
            count += 1
        }
        return count
    }

    /// 同步配方 5 秒撤销删除窗口内的临时隐藏集合：期间图库隐藏对应配方归属且撤销可无损恢复。
    func setTemporarilyHiddenRecipeIDs(_ ids: Set<UUID>) {
        guard temporarilyHiddenRecipeIDs != ids else { return }
        temporarilyHiddenRecipeIDs = ids
        if let active = selectedRecipeFilter, ids.contains(active.id) {
            selectedRecipeFilter = nil
            return
        }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rebuildFilteredViewState()
        } else {
            gridContentMutationVersion &+= 1
        }
    }

    /// 当用户重命名配方时，同步更新图库记录、快照与活跃配方索引名称（即使图库尚未懒加载也会落盘更新）。
    func renameRecipeAttribution(id: UUID, to rawNewName: String) {
        let trimmed = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if selectedRecipeFilter?.id == id {
            selectedRecipeFilter = GalleryRecipeFilter(id: id, name: trimmed)
        }
        if let pending = pendingDeletion {
            var changedPending = false
            let updatedSnapshots = pending.snapshots.map { snapshot -> GalleryUndoDeletion.RecordSnapshot in
                guard snapshot.stylePresetID == id else { return snapshot }
                changedPending = true
                let nextData = Self.updatingRecipeAttribution(
                    in: snapshot.snapshotData,
                    stylePresetID: id,
                    stylePresetName: trimmed
                )
                return snapshot.withRecipeAttribution(
                    stylePresetID: id,
                    stylePresetName: trimmed,
                    snapshotData: nextData
                )
            }
            if changedPending {
                pendingDeletion = GalleryUndoDeletion(id: pending.id, snapshots: updatedSnapshots)
            }
        }

        if !hasLoaded {
            var descriptor = FetchDescriptor<GalleryRecord>(
                predicate: #Predicate<GalleryRecord> { $0.stylePresetID == id }
            )
            descriptor.includePendingChanges = true
            guard let fetched = try? modelContext.fetch(descriptor), !fetched.isEmpty else { return }
            for record in fetched {
                record.stylePresetName = trimmed
                record.snapshotData = Self.updatingRecipeAttribution(
                    in: record.snapshotData,
                    stylePresetID: id,
                    stylePresetName: trimmed
                )
            }
            saveContext()
            return
        }

        var mutatedIDs: Set<UUID> = []
        for record in records where record.stylePresetID == id {
            guard record.stylePresetName != trimmed else { continue }
            record.stylePresetName = trimmed
            record.snapshotData = Self.updatingRecipeAttribution(
                in: record.snapshotData,
                stylePresetID: id,
                stylePresetName: trimmed
            )
            updateSearchEntry(for: record)
            mutatedIDs.insert(record.id)
        }
        guard !mutatedIDs.isEmpty else { return }
        saveContext()
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rebuildFilteredViewState()
        } else {
            applyIncrementalRecordMutations(for: mutatedIDs)
        }
    }

    /// 当配方被永久删除时，清除关联作品的配方归属标签与快照字段，绝不影响已生成的图片文件与提示词。
    func clearRecipeAttribution(for presetIDs: Set<UUID>) {
        guard !presetIDs.isEmpty else { return }
        temporarilyHiddenRecipeIDs.subtract(presetIDs)

        if let active = selectedRecipeFilter, presetIDs.contains(active.id) {
            selectedRecipeFilter = nil
        }

        if let pending = pendingDeletion {
            var changedPending = false
            let updatedSnapshots = pending.snapshots.map { snapshot -> GalleryUndoDeletion.RecordSnapshot in
                guard let presetID = snapshot.stylePresetID, presetIDs.contains(presetID) else {
                    return snapshot
                }
                changedPending = true
                let nextData = Self.updatingRecipeAttribution(
                    in: snapshot.snapshotData,
                    stylePresetID: nil,
                    stylePresetName: nil
                )
                return snapshot.withRecipeAttribution(
                    stylePresetID: nil,
                    stylePresetName: nil,
                    snapshotData: nextData
                )
            }
            if changedPending {
                pendingDeletion = GalleryUndoDeletion(id: pending.id, snapshots: updatedSnapshots)
            }
        }

        if !hasLoaded {
            var descriptor = FetchDescriptor<GalleryRecord>(
                predicate: #Predicate<GalleryRecord> { $0.stylePresetID != nil }
            )
            descriptor.includePendingChanges = true
            guard let fetched = try? modelContext.fetch(descriptor), !fetched.isEmpty else { return }
            var didMutate = false
            for record in fetched {
                guard let presetID = record.stylePresetID, presetIDs.contains(presetID) else { continue }
                record.stylePresetID = nil
                record.stylePresetName = nil
                record.snapshotData = Self.updatingRecipeAttribution(
                    in: record.snapshotData,
                    stylePresetID: nil,
                    stylePresetName: nil
                )
                didMutate = true
            }
            if didMutate {
                saveContext()
            }
            return
        }

        var mutatedIDs: Set<UUID> = []
        for record in records {
            guard let presetID = record.stylePresetID, presetIDs.contains(presetID) else { continue }
            record.stylePresetID = nil
            record.stylePresetName = nil
            record.snapshotData = Self.updatingRecipeAttribution(
                in: record.snapshotData,
                stylePresetID: nil,
                stylePresetName: nil
            )
            updateSearchEntry(for: record)
            mutatedIDs.insert(record.id)
        }
        guard !mutatedIDs.isEmpty else { return }
        saveContext()
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rebuildFilteredViewState()
        } else {
            applyIncrementalRecordMutations(for: mutatedIDs)
        }
    }

    private static func updatingRecipeAttribution(
        in rawSnapshotData: Data,
        stylePresetID: UUID?,
        stylePresetName: String?
    ) -> Data {
        guard !rawSnapshotData.isEmpty,
            var decoded = try? JSONDecoder().decode(GalleryGenerationSnapshot.self, from: rawSnapshotData)
        else {
            return rawSnapshotData
        }
        decoded.stylePresetID = stylePresetID
        decoded.stylePresetName = stylePresetName
        return (try? JSONEncoder().encode(decoded)) ?? rawSnapshotData
    }

    /// 跳过防抖等待，立即在后台完成文本过滤与词库中译英反查并写回界面状态。
    func applySearchNow() async {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        let rawQuery = searchText
        let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTagQuery = Self.normalizeTagName(trimmedQuery)

        guard !trimmedQuery.isEmpty else {
            matchedCatalogEnglishTags = []
            rebuildFilteredViewState()
            return
        }

        let catalog = tagCatalog
        let entries = orderedSearchEntries()
        let favoritesOnly = selectedFilter == .favorites
        let selectedTags = selectedCustomTags
        let selectedRecipeID = selectedRecipeFilter?.id
        let hiddenRecipeIDs = temporarilyHiddenRecipeIDs

        let catalogMatches: Set<String>
        if !cleanTagQuery.isEmpty {
            let items = (try? await catalog.searchTags(prefix: cleanTagQuery, limit: 24)) ?? []
            catalogMatches = Set(
                items.map { GRDBTagCatalogRepository.normalizeCanonicalTag($0.insertionTag) }
                    .filter { !$0.isEmpty }
            )
        } else {
            catalogMatches = []
        }

        let matchedIDs = await Self.executeBackgroundFilter(
            entries: entries,
            query: trimmedQuery,
            cleanTagQuery: cleanTagQuery,
            favoritesOnly: favoritesOnly,
            selectedTags: selectedTags,
            selectedRecipeID: selectedRecipeID,
            hiddenRecipeIDs: hiddenRecipeIDs,
            catalogMatches: catalogMatches
        )
        guard !Task.isCancelled, searchGeneration == generation else { return }
        matchedCatalogEnglishTags = catalogMatches
        applyFilteredRecordIDs(matchedIDs)
    }

    func refreshSearchCatalogMatchesNow() async {
        await applySearchNow()
    }

    func toggleFavoriteForSelected() {
        guard !selectedIDs.isEmpty else { return }
        let targetValue = !allSelectedAreFavorited
        var mutatedIDs: Set<UUID> = []
        for id in selectedIDs {
            guard let record = recordsByID[id] else { continue }
            if record.isFavorite != targetValue {
                record.isFavorite = targetValue
                updateSearchEntry(for: record)
                mutatedIDs.insert(id)
            }
        }
        guard !mutatedIDs.isEmpty else { return }
        saveContext()
        applyIncrementalRecordMutations(for: mutatedIDs)
    }

    func deleteRecords(ids: Set<UUID>) {
        let removed = removeRecordsFromContextAndMemory(ids: ids)
        guard !removed.isEmpty else { return }
        deleteImageFilesOnDisk(fileNames: removed.map(\.fileName))
    }

    /// 可撤销删除指定作品：立即从 SwiftData 与界面可见集合移除并平滑衔接大图焦点，
    /// 但暂留原图磁盘文件至撤销窗口到期或显式提交，支持窗口期内零损恢复。
    func deleteRecordsWithUndo(
        ids: Set<UUID>,
        autoCommitDelay: Duration? = .seconds(5)
    ) {
        guard !ids.isEmpty else { return }
        if pendingDeletion != nil {
            commitPendingDeletion()
        }

        let removed = removeRecordsFromContextAndMemory(ids: ids)
        guard !removed.isEmpty else { return }

        let deletion = GalleryUndoDeletion(snapshots: removed)
        pendingDeletion = deletion
        pendingDeletionCommitTask?.cancel()
        if let autoCommitDelay {
            let deletionID = deletion.id
            pendingDeletionCommitTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: autoCommitDelay)
                } catch {
                    return
                }
                guard let self, self.pendingDeletion?.id == deletionID else { return }
                self.commitPendingDeletion()
            }
        } else {
            pendingDeletionCommitTask = nil
        }
    }

    /// 撤销最近一次图库删图：利用暂存快照与完好保留的原图文件重建 SwiftData 记录并恢复排序、标签与筛选态；返回首个恢复作品 ID。
    @discardableResult
    func undoPendingDeletion() -> UUID? {
        pendingDeletionCommitTask?.cancel()
        pendingDeletionCommitTask = nil
        guard let pending = pendingDeletion else { return nil }
        pendingDeletion = nil

        var addedTagCounts: [String: Int] = [:]
        var restoredIDs: [UUID] = []

        for snapshot in pending.snapshots {
            guard recordsByID[snapshot.id] == nil else { continue }
            let record = snapshot.makeRecord()
            modelContext.insert(record)
            records.append(record)
            recordsByID[record.id] = record
            updateSearchEntry(for: record)
            for tag in record.customTags where !tag.isEmpty {
                addedTagCounts[tag, default: 0] += 1
            }
            restoredIDs.append(record.id)
        }

        guard !restoredIDs.isEmpty else { return nil }
        records.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id.uuidString > rhs.id.uuidString
        }
        saveContext()
        applyIncrementalTagCounts(added: addedTagCounts, removed: [:])
        rebuildFilteredViewState()
        return restoredIDs.first
    }

    /// 提交当前待撤销的图库删图，正式清缓存并在后台删除原图文件。
    func commitPendingDeletion() {
        pendingDeletionCommitTask?.cancel()
        pendingDeletionCommitTask = nil
        guard let pending = pendingDeletion else { return }
        pendingDeletion = nil

        let activeFileNames = Set(records.map(\.fileName))
        let filesToDelete = pending.fileNames.filter { !$0.isEmpty && !activeFileNames.contains($0) }
        guard !filesToDelete.isEmpty else { return }
        deleteImageFilesOnDisk(fileNames: filesToDelete)
    }

    func deleteSelectedRecords() {
        deleteRecords(ids: selectedIDs)
    }

    func deleteSelectedRecordsWithUndo(autoCommitDelay: Duration? = .seconds(5)) {
        deleteRecordsWithUndo(ids: selectedIDs, autoCommitDelay: autoCommitDelay)
    }

    private func removeRecordsFromContextAndMemory(ids: Set<UUID>) -> [GalleryUndoDeletion.RecordSnapshot] {
        guard !ids.isEmpty else { return [] }
        let targets = ids.compactMap { recordsByID[$0] }
        guard !targets.isEmpty else { return [] }
        invalidatePendingSearch()

        let previousFilteredIDs = filteredRecords.map(\.id)
        let deletedViewerIndex = viewerRecordID.flatMap { previousFilteredIDs.firstIndex(of: $0) }
        let snapshots = targets.map { GalleryUndoDeletion.RecordSnapshot(record: $0) }
        var removedTagCounts: [String: Int] = [:]

        for record in targets {
            for tag in record.customTags where !tag.isEmpty {
                removedTagCounts[tag, default: 0] += 1
            }
            modelContext.delete(record)
        }
        saveContext()

        records.removeAll { ids.contains($0.id) }
        for id in ids {
            recordsByID.removeValue(forKey: id)
            searchEntriesByID.removeValue(forKey: id)
        }
        selectedIDs.subtract(ids)
        if let activeID = activeMetadataRecord?.id, ids.contains(activeID) {
            activeMetadataRecord = nil
        }
        if let activeTagID = activeTagEditorRecord?.id, ids.contains(activeTagID) {
            activeTagEditorRecord = nil
        }
        applyIncrementalTagCounts(added: [:], removed: removedTagCounts)
        removeItemsFromVisibleState(ids: ids)
        pruneSelectedCustomTags()

        if let currentViewerID = viewerRecordID, ids.contains(currentViewerID) {
            let remaining = filteredRecords
            if remaining.isEmpty {
                isViewerPresented = false
                viewerRecordID = nil
            } else if let deletedViewerIndex {
                let nextIndex = min(deletedViewerIndex, remaining.count - 1)
                viewerRecordID = remaining[nextIndex].id
            } else {
                viewerRecordID = remaining.first?.id
            }
        }
        if records.isEmpty {
            exitSelectionMode()
        }
        return snapshots
    }

    private func deleteImageFilesOnDisk(fileNames: [String]) {
        guard !fileNames.isEmpty else { return }
        GalleryImagePipeline.removeCachedImages(for: fileNames, imageFiles: imageFiles)

        // 磁盘删图移出主线程，避免批量删除阻塞 UI 帧率
        if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
            pendingDiskOperationCount += 1
            Task { [weak self] in
                defer {
                    if let self {
                        self.pendingDiskOperationCount = max(0, self.pendingDiskOperationCount - 1)
                    }
                }
                await Self.deleteFilesOnDisk(fileNames: fileNames, store: diskStore)
                self?.onStorageMutated?()
            }
        } else {
            for fileName in fileNames {
                do {
                    try imageFiles.deleteImage(fileName: fileName)
                } catch {
                    Log.storage.error("删除图库原图文件失败: \(String(describing: error))")
                }
            }
            onStorageMutated?()
        }
    }

    func deleteAllRecords() {
        var fileNamesToDelete = Set(records.map(\.fileName))
        if let pendingDeletion {
            fileNamesToDelete.formUnion(pendingDeletion.fileNames)
        }
        fileNamesToDelete.formUnion(pendingRollbackFileNames)
        if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
            fileNamesToDelete.formUnion(diskStore.snapshotImageFileNames())
        }

        clearGeneration &+= 1
        pendingDeletionCommitTask?.cancel()
        pendingDeletionCommitTask = nil
        pendingDeletion = nil
        deferredSaveTask?.cancel()
        deferredSaveTask = nil
        pendingRollbackFileNames.removeAll()
        pendingDeferredInsertedRecords.removeAll()
        searchTask?.cancel()
        searchTask = nil

        do {
            try modelContext.delete(model: GalleryRecord.self)
            try modelContext.save()
        } catch {
            Log.storage.error("批量清空图库 SwiftData 记录失败: \(String(describing: error))")
            errorMessage = String(localized: "清空图库记录失败")
        }

        records = []
        recordsByID.removeAll()
        searchEntriesByID.removeAll()
        selectedIDs.removeAll()
        selectedCustomTags.removeAll()
        selectedRecipeFilter = nil
        matchedCatalogEnglishTags.removeAll()
        isSelecting = false
        isViewerPresented = false
        viewerRecordID = nil
        activeMetadataRecord = nil
        activeTagEditorRecord = nil
        rebuildTagStats()
        rebuildFilteredViewState()

        GalleryImagePipeline.clearAllCaches()

        if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
            let snapshotFileNames = Array(fileNamesToDelete)
            pendingDiskOperationCount += 1
            Task { [weak self] in
                defer {
                    if let self {
                        self.pendingDiskOperationCount = max(0, self.pendingDiskOperationCount - 1)
                    }
                }
                await Self.deleteFilesOnDisk(fileNames: snapshotFileNames, store: diskStore)
                self?.onStorageMutated?()
            }
        } else {
            do {
                try imageFiles.removeAllImages()
            } catch {
                Log.storage.error("清空图库磁盘文件失败: \(String(describing: error))")
            }
            onStorageMutated?()
        }
    }

    func loadImageData(for record: GalleryRecord) -> Data? {
        try? imageFiles.loadImageData(fileName: record.fileName)
    }

    func outputFormat(for record: GalleryRecord) -> ImageOutputFormat {
        ImageOutputFormat(rawValue: record.formatRawValue) ?? .png
    }

    func outputFormat(for item: GalleryItem) -> ImageOutputFormat {
        ImageOutputFormat(rawValue: item.formatRawValue) ?? .png
    }

    func decodedSnapshot(for record: GalleryRecord) -> GalleryGenerationSnapshot {
        if !record.snapshotData.isEmpty,
            let decoded = try? JSONDecoder().decode(
                GalleryGenerationSnapshot.self,
                from: record.snapshotData
            )
        {
            return decoded
        }
        let fallbackParams = ImageGenerationParams(
            model: NovelImageModel(rawIdentifier: record.modelIdentifier),
            prompt: record.prompt,
            negativePrompt: record.negativePrompt,
            resolution: .custom(width: record.width, height: record.height)
        )
        return GalleryGenerationSnapshot(params: fallbackParams)
    }

    func shareItem(for record: GalleryRecord) -> GeneratedImageShareItem? {
        guard !record.fileName.isEmpty else { return nil }
        return GeneratedImageShareItem(
            imageFiles: imageFiles,
            fileName: record.fileName,
            format: outputFormat(for: record)
        )
    }

    func shareItem(for item: GalleryItem) -> GeneratedImageShareItem? {
        guard !item.fileName.isEmpty else { return nil }
        return GeneratedImageShareItem(
            imageFiles: imageFiles,
            fileName: item.fileName,
            format: outputFormat(for: item)
        )
    }

    func shareItemsForSelected() -> [GeneratedImageShareItem] {
        records
            .filter { selectedIDs.contains($0.id) }
            .compactMap { shareItem(for: $0) }
    }

    /// 按需构造可供原生 `UIActivityViewController` 分享的文件 URL 或图像数据（避免在多选拖选期间每帧 O(N) 构造 ShareLink 数组）。
    func shareActivityItemsForSelected() -> [Any] {
        var result: [Any] = []
        for record in records where selectedIDs.contains(record.id) && !record.fileName.isEmpty {
            if let fileURL = imageFiles.imageFileURL(fileName: record.fileName) {
                result.append(fileURL)
            } else if let data = try? imageFiles.loadImageData(fileName: record.fileName), !data.isEmpty {
                result.append(data)
            }
        }
        return result
    }

    func saveRecordsToPhotos(ids: Set<UUID>) async {
        guard !ids.isEmpty, !isSavingPhotos else { return }
        let targets = records.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }

        isSavingPhotos = true
        defer { isSavingPhotos = false }

        var diskFileURLs: [URL] = []
        var memoryFallbackRecords: [GalleryRecord] = []
        for record in targets {
            if let fileURL = imageFiles.imageFileURL(fileName: record.fileName) {
                diskFileURLs.append(fileURL)
            } else {
                memoryFallbackRecords.append(record)
            }
        }

        var savedAny = false
        if !diskFileURLs.isEmpty {
            do {
                try await PhotoLibrarySaver.saveImageFileURLs(diskFileURLs)
                savedAny = true
            } catch {
                photoSaveErrorFeedbackCount += 1
                applyPhotoSaveError(error)
                return
            }
        }

        for record in memoryFallbackRecords {
            guard let data = loadImageData(for: record) else { continue }
            do {
                try await PhotoLibrarySaver.saveImageData(data)
                savedAny = true
            } catch {
                photoSaveErrorFeedbackCount += 1
                applyPhotoSaveError(error)
                return
            }
        }

        if savedAny {
            photoSaveSuccessFeedbackCount += 1
        }
    }

    func saveSelectedToPhotos() async {
        await saveRecordsToPhotos(ids: selectedIDs)
    }

    func presentError(_ message: String) {
        errorMessage = message
    }

    func clearError() {
        errorMessage = nil
    }

    // MARK: - Private State Builders

    private func applyPhotoSaveError(_ error: PhotoLibrarySaver.SaveError) {
        switch error {
        case .unauthorized:
            errorMessage = String(localized: "未获得相册写入权限，请在系统设置中允许访问相册")
        case .saveFailed:
            errorMessage = String(localized: "保存图片到相册失败")
        }
    }

    private func rebuildRecordIndices() {
        var byID: [UUID: GalleryRecord] = [:]
        byID.reserveCapacity(records.count)
        for record in records {
            byID[record.id] = record
        }
        recordsByID = byID
        // 首屏冷加载延迟构建全量搜索条目索引：仅在用户实际执行搜索时按需惰性构建并缓存
        searchEntriesByID.removeAll(keepingCapacity: false)
    }

    private func updateSearchEntry(for record: GalleryRecord) {
        guard !searchEntriesByID.isEmpty else { return }
        searchEntriesByID[record.id] = GallerySearchEntry(record: record)
    }

    /// 作废一切在途异步搜索任务，防止晚到的旧词库反查结果覆写最新的筛选、收藏、删图或入库状态。
    private func invalidatePendingSearch() {
        if searchTask != nil {
            searchTask?.cancel()
            searchTask = nil
        }
        searchGeneration &+= 1
    }

    private func orderedSearchEntries() -> [GallerySearchEntry] {
        records.map { record in
            if let cached = searchEntriesByID[record.id] {
                return cached
            }
            let entry = GallerySearchEntry(record: record)
            searchEntriesByID[record.id] = entry
            return entry
        }
    }

    private func rebuildTagStats() {
        var counts: [String: Int] = [:]
        for record in records {
            for tag in record.customTags where !tag.isEmpty {
                counts[tag, default: 0] += 1
            }
        }
        for tag in standaloneCustomTags where !tag.isEmpty {
            let alreadyExists = counts.keys.contains {
                $0.caseInsensitiveCompare(tag) == .orderedSame
            }
            if !alreadyExists {
                counts[tag] = 0
            }
        }
        customTagCounts = counts
        allCustomTags = counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func rebuildFilteredViewState() {
        invalidatePendingSearch()
        let matched = filteredRecords(searchQuery: searchText)
        applyFilteredRecords(matched)
    }

    private func applyFilteredRecordIDs(_ ids: [UUID]) {
        let matched = orderedForDisplay(ids.compactMap { recordsByID[$0] })
        applyFilteredRecords(matched)
    }

    /// `records` 与后台过滤结果恒为「新在前」；展示顺序为「最早在前」时精确反转（同时间戳并列也一并反转）。
    private func orderedForDisplay(_ newestFirst: [GalleryRecord]) -> [GalleryRecord] {
        switch displayPreferences.sortOrder {
        case .newestFirst:
            newestFirst
        case .oldestFirst:
            newestFirst.reversed()
        }
    }

    private func applyFilteredRecords(_ matched: [GalleryRecord]) {
        filteredRecords = matched
        let items = matched.map(GalleryItem.init(record:))
        filteredItems = items
        rebuildVisibleLocationIndices()
        gridStructureVersion &+= 1
        lastMutatedItemIDs = []
    }

    private func rebuildVisibleLocationIndices() {
        var itemIndexMap: [UUID: Int] = [:]
        itemIndexMap.reserveCapacity(filteredItems.count)
        for (index, item) in filteredItems.enumerated() {
            itemIndexMap[item.id] = index
        }
        filteredItemIndexByID = itemIndexMap
    }

    private func insertTagSorted(_ tag: String) {
        var low = 0
        var high = allCustomTags.count
        while low < high {
            let mid = (low + high) / 2
            if allCustomTags[mid].localizedStandardCompare(tag) == .orderedAscending {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low < allCustomTags.count && allCustomTags[low] == tag {
            return
        }
        allCustomTags.insert(tag, at: low)
    }

    private func removeTagFromSortedList(_ tag: String) {
        if let idx = allCustomTags.firstIndex(of: tag) {
            allCustomTags.remove(at: idx)
        }
    }

    private func applyIncrementalTagCounts(added: [String: Int], removed: [String: Int]) {
        guard !added.isEmpty || !removed.isEmpty else { return }

        var counts = customTagCounts
        var tagsAddedToList: [String] = []
        var tagsRemovedFromList: [String] = []

        for (tag, delta) in added where !tag.isEmpty && delta > 0 {
            let previous = counts[tag]
            if previous == nil {
                // 若存在仅大小写不同的 0 计数孤立标签，归并移除它以与 rebuildTagStats 一致
                if let shadowKey = counts.first(where: {
                    $0.value == 0 && $0.key.caseInsensitiveCompare(tag) == .orderedSame
                })?.key {
                    counts.removeValue(forKey: shadowKey)
                    tagsRemovedFromList.append(shadowKey)
                }
                counts[tag] = delta
                tagsAddedToList.append(tag)
            } else {
                counts[tag] = (previous ?? 0) + delta
            }
        }

        for (tag, delta) in removed where !tag.isEmpty && delta > 0 {
            guard let current = counts[tag] else { continue }
            let next = current - delta
            if next > 0 {
                counts[tag] = next
            } else {
                counts.removeValue(forKey: tag)
                tagsRemovedFromList.append(tag)
                // 检查是否有同名的孤立标签（忽略大小写）需要以 0 计数保留
                let matchingStandalones = standaloneCustomTags.filter {
                    !$0.isEmpty && $0.caseInsensitiveCompare(tag) == .orderedSame
                }
                for standalone in matchingStandalones {
                    let existsCaseInsensitive = counts.keys.contains {
                        $0.caseInsensitiveCompare(standalone) == .orderedSame
                    }
                    if !existsCaseInsensitive {
                        counts[standalone] = 0
                        tagsAddedToList.append(standalone)
                    }
                }
            }
        }

        customTagCounts = counts
        for tag in tagsRemovedFromList {
            removeTagFromSortedList(tag)
        }
        for tag in tagsAddedToList {
            insertTagSorted(tag)
        }
    }

    private func matchesCurrentCriteria(record: GalleryRecord) -> Bool {
        if selectedFilter == .favorites && !record.isFavorite {
            return false
        }
        if !selectedCustomTags.isEmpty {
            let recordTags = Set(record.customTags)
            if !selectedCustomTags.isSubset(of: recordTags) {
                return false
            }
        }
        if let selectedRecipeID = selectedRecipeFilter?.id {
            guard record.stylePresetID == selectedRecipeID, !temporarilyHiddenRecipeIDs.contains(selectedRecipeID)
            else {
                return false
            }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        let entry = searchEntriesByID[record.id] ?? GallerySearchEntry(record: record)
        let cleanTagQuery = Self.normalizeTagName(query)
        let lowercasedQuery = query.lowercased()
        if entry.lowercasedSearchBlob.contains(lowercasedQuery) {
            return true
        }
        if let lowercasedRecipeName = entry.lowercasedRecipeName,
            !(entry.stylePresetID.map { temporarilyHiddenRecipeIDs.contains($0) } ?? false),
            lowercasedRecipeName.contains(lowercasedQuery)
        {
            return true
        }
        if !cleanTagQuery.isEmpty {
            let lowercasedTagQuery = cleanTagQuery.lowercased()
            if entry.lowercasedCustomTags.contains(where: { $0.contains(lowercasedTagQuery) }) {
                return true
            }
        }
        if !matchedCatalogEnglishTags.isEmpty {
            let tokens = Self.normalizedPromptTokens(from: entry.rawPrompt)
            if !tokens.isDisjoint(with: matchedCatalogEnglishTags) {
                return true
            }
        }
        return false
    }

    /// 针对单条或小批记录的收藏/改标签变更执行增量更新：
    /// 1) 仍在可见集中的记录直接 O(1) 原地替换 `filteredItems` 条目，不重排不重建；
    /// 2) 仅当筛选命中集合变化时才对变更记录执行定点插入/移除。
    private func applyIncrementalRecordMutations(for ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        invalidatePendingSearch()

        var inPlaceUpdatedIDs: Set<UUID> = []
        var idsToRemove: Set<UUID> = []
        var recordsToInsert: [GalleryRecord] = []

        for id in ids {
            guard let record = recordsByID[id] else { continue }
            let currentlyVisible = filteredItemIndexByID[id] != nil
            let shouldBeVisible = matchesCurrentCriteria(record: record)
            if currentlyVisible && shouldBeVisible {
                let updatedItem = GalleryItem(record: record)
                if let itemIdx = filteredItemIndexByID[id], filteredItems.indices.contains(itemIdx) {
                    filteredItems[itemIdx] = updatedItem
                }
                inPlaceUpdatedIDs.insert(id)
            } else if currentlyVisible && !shouldBeVisible {
                idsToRemove.insert(id)
            } else if !currentlyVisible && shouldBeVisible {
                recordsToInsert.append(record)
            }
        }

        if !idsToRemove.isEmpty {
            removeItemsFromVisibleState(ids: idsToRemove)
        }
        if !recordsToInsert.isEmpty {
            insertRecordsIntoVisibleState(recordsToInsert)
        }
        if idsToRemove.isEmpty && recordsToInsert.isEmpty && !inPlaceUpdatedIDs.isEmpty {
            lastMutatedItemIDs = inPlaceUpdatedIDs
            gridContentMutationVersion &+= 1
        }
    }

    private func insertRecordsIncrementally(_ newestFirst: [GalleryRecord]) {
        let matching = newestFirst.filter { matchesCurrentCriteria(record: $0) }
        guard !matching.isEmpty else { return }
        insertRecordsIntoVisibleState(matching)
    }

    private func insertRecordsIntoVisibleState(_ inserting: [GalleryRecord]) {
        guard !inserting.isEmpty else { return }
        let sortOrder = displayPreferences.sortOrder

        // 按 records 中相对顺序排序，保证多条同时间戳记录插入后与全量重建完全一致
        let orderIndex: [UUID: Int]
        if inserting.count > 1
            || filteredRecords.contains(where: { existing in
                inserting.contains { $0.createdAt == existing.createdAt }
            })
        {
            var map: [UUID: Int] = [:]
            map.reserveCapacity(records.count)
            for (idx, record) in records.enumerated() {
                map[record.id] = idx
            }
            orderIndex = map
        } else {
            orderIndex = [:]
        }

        let orderedInsertions: [GalleryRecord]
        if orderIndex.isEmpty {
            orderedInsertions = inserting
        } else {
            orderedInsertions = inserting.sorted { lhs, rhs in
                Self.precedes(
                    lhs.createdAt, id: lhs.id, rhs.createdAt, id: rhs.id,
                    sortOrder: sortOrder, orderIndex: orderIndex
                )
            }
        }

        for record in orderedInsertions {
            guard filteredItemIndexByID[record.id] == nil else { continue }
            // 在已排序的 filteredRecords / filteredItems 中二分定位插入
            let itemPos = insertionIndex(
                forCreatedAt: record.createdAt,
                id: record.id,
                in: filteredItems,
                sortOrder: sortOrder,
                orderIndex: orderIndex
            )
            filteredRecords.insert(record, at: itemPos)
            filteredItems.insert(GalleryItem(record: record), at: itemPos)
        }

        rebuildVisibleLocationIndices()
        gridStructureVersion &+= 1
        lastMutatedItemIDs = []
    }

    private func removeItemsFromVisibleState(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let anyVisible = ids.contains { filteredItemIndexByID[$0] != nil }
        guard anyVisible else { return }

        filteredRecords.removeAll { ids.contains($0.id) }
        filteredItems.removeAll { ids.contains($0.id) }

        rebuildVisibleLocationIndices()
        gridStructureVersion &+= 1
        lastMutatedItemIDs = []
    }

    /// 展示顺序下 lhs 是否排在 rhs 之前：「新在前」为 `(createdAt 降序, records 下标升序)`，
    /// 「最早在前」为其精确反转 `(createdAt 升序, records 下标降序)`。
    private static func precedes(
        _ lhsDate: Date,
        id lhsID: UUID,
        _ rhsDate: Date,
        id rhsID: UUID,
        sortOrder: GallerySortOrder,
        orderIndex: [UUID: Int]
    ) -> Bool {
        let lhsOrder = orderIndex[lhsID] ?? Int.max
        let rhsOrder = orderIndex[rhsID] ?? Int.max
        switch sortOrder {
        case .newestFirst:
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            return lhsOrder < rhsOrder
        case .oldestFirst:
            if lhsDate != rhsDate { return lhsDate < rhsDate }
            return lhsOrder > rhsOrder
        }
    }

    private func insertionIndex(
        forCreatedAt date: Date,
        id: UUID,
        in array: [GalleryItem],
        sortOrder: GallerySortOrder,
        orderIndex: [UUID: Int]
    ) -> Int {
        // 常见新图快速路径：「新在前」落在头部、「最早在前」落在尾部，均 O(1)
        switch sortOrder {
        case .newestFirst:
            guard let first = array.first else { return 0 }
            if date > first.createdAt { return 0 }
        case .oldestFirst:
            guard let last = array.last else { return 0 }
            if date > last.createdAt { return array.count }
        }

        var low = 0
        var high = array.count
        while low < high {
            let mid = (low + high) / 2
            let midItem = array[mid]
            if Self.precedes(
                midItem.createdAt, id: midItem.id, date, id: id,
                sortOrder: sortOrder, orderIndex: orderIndex
            ) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }

    /// 测试辅助：基于当前 `records`、`standaloneCustomTags` 与筛选条件执行一次纯全量重建，供等价性单测与增量结果逐项对比。
    func computeFullRebuildComparisonSnapshot() -> (
        filteredItems: [GalleryItem],
        customTagCounts: [String: Int],
        allCustomTags: [String]
    ) {
        var counts: [String: Int] = [:]
        for record in records {
            for tag in record.customTags where !tag.isEmpty {
                counts[tag, default: 0] += 1
            }
        }
        for tag in standaloneCustomTags where !tag.isEmpty {
            let alreadyExists = counts.keys.contains {
                $0.caseInsensitiveCompare(tag) == .orderedSame
            }
            if !alreadyExists {
                counts[tag] = 0
            }
        }
        let sortedTags = counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let matched = filteredRecords(searchQuery: searchText)
        let items = matched.map(GalleryItem.init(record:))
        return (items, counts, sortedTags)
    }

    private func handleSearchTextChanged() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration &+= 1
        let generation = searchGeneration
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        // 清空搜索词时无需等待防抖，立即恢复非搜索视图
        guard !trimmedQuery.isEmpty else {
            matchedCatalogEnglishTags = []
            rebuildFilteredViewState()
            return
        }

        let cleanTagQuery = Self.normalizeTagName(trimmedQuery)
        let debounce = searchDebounceDuration
        let catalog = tagCatalog

        searchTask = Task { [weak self] in
            do {
                try await Task.sleep(for: debounce)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.searchGeneration == generation else {
                return
            }

            let entries = self.orderedSearchEntries()
            let favoritesOnly = self.selectedFilter == .favorites
            let selectedTags = self.selectedCustomTags
            let selectedRecipeID = self.selectedRecipeFilter?.id
            let hiddenRecipeIDs = self.temporarilyHiddenRecipeIDs

            let initialIDs = await Self.executeBackgroundFilter(
                entries: entries,
                query: trimmedQuery,
                cleanTagQuery: cleanTagQuery,
                favoritesOnly: favoritesOnly,
                selectedTags: selectedTags,
                selectedRecipeID: selectedRecipeID,
                hiddenRecipeIDs: hiddenRecipeIDs,
                catalogMatches: []
            )
            guard !Task.isCancelled, self.searchGeneration == generation else { return }
            self.matchedCatalogEnglishTags = []
            self.applyFilteredRecordIDs(initialIDs)

            guard !cleanTagQuery.isEmpty else { return }
            let catalogItems = (try? await catalog.searchTags(prefix: cleanTagQuery, limit: 24)) ?? []
            guard !Task.isCancelled, self.searchGeneration == generation else { return }

            let nextMatches = Set(
                catalogItems.map { GRDBTagCatalogRepository.normalizeCanonicalTag($0.insertionTag) }
                    .filter { !$0.isEmpty }
            )
            guard !nextMatches.isEmpty else { return }

            let expandedIDs = await Self.executeBackgroundFilter(
                entries: entries,
                query: trimmedQuery,
                cleanTagQuery: cleanTagQuery,
                favoritesOnly: favoritesOnly,
                selectedTags: selectedTags,
                selectedRecipeID: selectedRecipeID,
                hiddenRecipeIDs: hiddenRecipeIDs,
                catalogMatches: nextMatches
            )
            guard !Task.isCancelled, self.searchGeneration == generation else { return }
            self.matchedCatalogEnglishTags = nextMatches
            if expandedIDs != initialIDs {
                self.applyFilteredRecordIDs(expandedIDs)
            }
        }
    }

    @discardableResult
    private func commitPreparedIngest(_ prepared: [PreparedGalleryIngest], deferSave: Bool) -> Bool {
        invalidatePendingSearch()
        var insertedRecords: [GalleryRecord] = []
        insertedRecords.reserveCapacity(prepared.count)
        let writtenFileNames = prepared.map(\.fileName)

        for item in prepared {
            let record = GalleryRecord(
                id: item.recordID,
                createdAt: item.createdAt,
                fileName: item.fileName,
                formatRawValue: item.formatRawValue,
                width: item.width,
                height: item.height,
                modelIdentifier: item.modelIdentifier,
                prompt: item.prompt,
                negativePrompt: item.negativePrompt,
                isFavorite: false,
                stylePresetID: item.stylePresetID,
                stylePresetName: item.stylePresetName,
                snapshotData: item.snapshotData
            )
            modelContext.insert(record)
            insertedRecords.append(record)
        }

        let newestFirst = Array(insertedRecords.reversed())
        records.insert(contentsOf: newestFirst, at: 0)
        for record in newestFirst {
            recordsByID[record.id] = record
            searchEntriesByID[record.id] = GallerySearchEntry(record: record)
        }
        insertRecordsIncrementally(newestFirst)

        if deferSave {
            scheduleDeferredSave(writtenFileNames: writtenFileNames, insertedRecords: insertedRecords)
            return true
        }
        if !saveContext(rollingBackFileNamesOnFailure: writtenFileNames) {
            rollbackInsertedRecords(insertedRecords)
            return false
        }
        return true
    }

    private func scheduleDeferredSave(writtenFileNames: [String], insertedRecords: [GalleryRecord]) {
        pendingRollbackFileNames.append(contentsOf: writtenFileNames)
        pendingDeferredInsertedRecords.append(contentsOf: insertedRecords)
        deferredSaveTask?.cancel()
        deferredSaveTask = Task { [weak self] in
            // 让出当前动画首帧，合并同一批次内的连续入库保存
            await Task.yield()
            guard !Task.isCancelled, let self else { return }
            let rollbackFiles = self.pendingRollbackFileNames
            let pendingRecords = self.pendingDeferredInsertedRecords
            self.pendingRollbackFileNames.removeAll()
            self.pendingDeferredInsertedRecords.removeAll()
            self.deferredSaveTask = nil
            if !self.saveContext(rollingBackFileNamesOnFailure: rollbackFiles) {
                self.rollbackInsertedRecords(pendingRecords)
                self.onStorageMutated?()
            }
        }
    }

    private func rollbackInsertedRecords(_ inserted: [GalleryRecord]) {
        let ids = Set(inserted.map(\.id))
        for record in inserted {
            modelContext.delete(record)
            recordsByID.removeValue(forKey: record.id)
            searchEntriesByID.removeValue(forKey: record.id)
        }
        records.removeAll { ids.contains($0.id) }
        rebuildTagStats()
        rebuildFilteredViewState()
    }

    private func recordRecentTag(_ tag: String) {
        recentCustomTags.removeAll { $0 == tag }
        recentCustomTags.insert(tag, at: 0)
        if recentCustomTags.count > Self.recentTagsLimit {
            recentCustomTags.removeLast(recentCustomTags.count - Self.recentTagsLimit)
        }
        persistRecentCustomTags()
    }

    private func forgetRecentTag(_ tag: String) {
        guard recentCustomTags.contains(tag) else { return }
        recentCustomTags.removeAll { $0 == tag }
        persistRecentCustomTags()
    }

    private func persistRecentCustomTags() {
        userDefaults?.set(recentCustomTags, forKey: Self.recentTagsDefaultsKey)
    }

    private func pruneSelectedCustomTags() {
        let existing = Set(allCustomTags)
        let pruned = selectedCustomTags.intersection(existing)
        if pruned != selectedCustomTags {
            selectedCustomTags = pruned
        }
    }

    @discardableResult
    private func saveContext(rollingBackFileNamesOnFailure rollbackFileNames: [String] = []) -> Bool {
        do {
            try modelContext.save()
            return true
        } catch {
            Log.storage.error("保存图库 SwiftData 上下文失败: \(String(describing: error))")
            errorMessage = String(localized: "保存图库记录失败")
            if !rollbackFileNames.isEmpty {
                if let diskStore = imageFiles as? ApplicationSupportImageFileStore {
                    Task {
                        await Self.deleteFilesOnDisk(fileNames: rollbackFileNames, store: diskStore)
                    }
                } else {
                    for fileName in rollbackFileNames {
                        try? imageFiles.deleteImage(fileName: fileName)
                    }
                }
            }
            return false
        }
    }

    private func persistStandaloneCustomTags() {
        guard let userDefaults else { return }
        let sorted = standaloneCustomTags.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        userDefaults.set(sorted, forKey: Self.standaloneTagsDefaultsKey)
    }

    private static func loadStandaloneCustomTags(from userDefaults: UserDefaults?) -> Set<String> {
        guard let stored = userDefaults?.stringArray(forKey: standaloneTagsDefaultsKey) else {
            return []
        }
        return Set(stored.map(normalizeTagName).filter { !$0.isEmpty })
    }

    // MARK: - Background Workers

    private static func executeBackgroundFilter(
        entries: [GallerySearchEntry],
        query: String,
        cleanTagQuery: String,
        favoritesOnly: Bool,
        selectedTags: Set<String>,
        selectedRecipeID: UUID? = nil,
        hiddenRecipeIDs: Set<UUID> = [],
        catalogMatches: Set<String>
    ) async -> [UUID] {
        await GalleryBackgroundWorker.executeBackgroundFilter(
            entries: entries,
            query: query,
            cleanTagQuery: cleanTagQuery,
            favoritesOnly: favoritesOnly,
            selectedTags: selectedTags,
            selectedRecipeID: selectedRecipeID,
            hiddenRecipeIDs: hiddenRecipeIDs,
            catalogMatches: catalogMatches
        )
    }

    nonisolated private static func filterSearchEntries(
        _ entries: [GallerySearchEntry],
        query: String,
        cleanTagQuery: String,
        favoritesOnly: Bool,
        selectedTags: Set<String>,
        selectedRecipeID: UUID? = nil,
        hiddenRecipeIDs: Set<UUID> = [],
        catalogMatches: Set<String>
    ) -> [UUID] {
        GalleryBackgroundWorker.filterSearchEntries(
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

    private static func prepareAndWriteDiskBatch(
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
        await GalleryBackgroundWorker.prepareAndWriteDiskBatch(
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

    nonisolated private static func prepareAndWriteSyncBatch(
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
        GalleryBackgroundWorker.prepareAndWriteSyncBatch(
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

    private static func deleteFilesOnDisk(fileNames: [String], store: ApplicationSupportImageFileStore) async {
        await GalleryBackgroundWorker.deleteFilesOnDisk(fileNames: fileNames, store: store)
    }

    nonisolated private static func normalizeTagName(_ raw: String) -> String {
        GalleryBackgroundWorker.normalizeTagName(raw)
    }

    nonisolated private static func normalizedPromptTokens(from prompt: String) -> Set<String> {
        GalleryBackgroundWorker.normalizedPromptTokens(from: prompt)
    }

    private static func stateSortRank(_ state: GalleryTagSelectionState) -> Int {
        switch state {
        case .all:
            return 0
        case .partial:
            return 1
        case .none:
            return 2
        }
    }
}

#if DEBUG
    extension GalleryModel {
        static func preview(dependencies: AppDependencies = .preview()) -> GalleryModel {
            GalleryModel(
                modelContainer: dependencies.modelContainer,
                imageFiles: dependencies.imageFiles,
                tagCatalog: dependencies.tagCatalog,
                userDefaults: nil
            )
        }
    }
#endif
