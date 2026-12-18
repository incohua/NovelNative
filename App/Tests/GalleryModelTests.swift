import Foundation
import NovelCore
import SwiftData
import Testing

@testable import NovelNative

@MainActor
struct GalleryModelTests {
    @Test("生成结果自动写入文件存储与 SwiftData，且支持筛选与关键词检索")
    func ingestFilterAndSearch() async throws {
        let imageFiles = InMemoryImageFileStore()
        let model = TestModelFactory.makeGalleryModel(imageFiles: imageFiles)

        let v45Params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, silver hair, floating petals",
            negativePrompt: "blurry"
        )
        let v5Params = ImageGenerationParams(
            model: .v5Full,
            prompt: "cyberpunk city, neon rain",
            negativePrompt: "lowres"
        )

        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47, 0x01]), seed: 1001, format: .png)],
            params: v45Params
        )
        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47, 0x02, 0x03]), seed: 2002, format: .png)],
            params: v5Params
        )

        #expect(GalleryFilter.allCases == [.all, .favorites])
        #expect(model.records.count == 2)
        #expect(try imageFiles.totalAllocatedBytes() == 11)

        model.selectedFilter = .all
        model.searchText = "PETALS"
        await model.applySearchNow()
        #expect(model.filteredRecords.count == 1)
        #expect(model.filteredRecords.first?.modelIdentifier == "nai-diffusion-4-5-full")

        let target = try #require(model.filteredRecords.first)
        model.toggleFavorite(target)
        model.searchText = ""
        model.selectedFilter = .favorites
        #expect(model.filteredRecords.count == 1)
        #expect(model.filteredRecords.first?.id == target.id)
    }

    @Test("多选批量收藏、批量删除与清空全部存储时同步移除原图文件")
    func batchActionsAndStorageCleanup() throws {
        let imageFiles = InMemoryImageFileStore()
        let model = TestModelFactory.makeGalleryModel(imageFiles: imageFiles)

        let params = ImageGenerationParams(model: .v45Full, prompt: "scenic mountain")
        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([1, 2, 3, 4]), format: .png),
                GeneratedImage(data: Data([5, 6, 7, 8, 9]), format: .png),
                GeneratedImage(data: Data([10, 11]), format: .webp),
            ],
            params: params
        )
        #expect(model.records.count == 3)
        #expect(try imageFiles.totalAllocatedBytes() == 11)

        model.enterSelectionMode()
        model.toggleSelectAllFiltered()
        #expect(model.selectedIDs.count == 3)
        #expect(model.areAllFilteredSelected)

        model.toggleFavoriteForSelected()
        #expect(model.records.allSatisfy { $0.isFavorite })

        let firstRecord = try #require(model.records.first)
        model.selectedIDs = [firstRecord.id]
        model.deleteSelectedRecords()

        #expect(model.records.count == 2)
        #expect(model.loadImageData(for: firstRecord) == nil)

        model.deleteAllRecords()
        #expect(model.records.isEmpty)
        #expect(try imageFiles.totalAllocatedBytes() == 0)
        #expect(!model.isSelecting)
    }

    @Test("同款生成参数快照无损还原采样参数、重绘基础模型与多角色配置")
    func sameStyleSnapshotRoundTrip() throws {
        let dependencies = AppDependencies.preview()
        let app = AppModel(dependencies: dependencies)

        let character = CharacterPrompt(
            prompt: "1girl, twin tails",
            negativePrompt: "hat",
            center: PromptCoordinates(x: 0.3, y: 0.5)
        )
        let sourceParams = ImageGenerationParams(
            model: .v45FullInpainting,
            prompt: "sunlit classroom",
            negativePrompt: "monochrome",
            qualityToggle: false,
            ucPreset: .light,
            resolution: .largeLandscape,
            steps: 34,
            scale: 6.2,
            cfgRescale: 0.25,
            sampler: .dpmpp2M,
            noiseSchedule: .exponential,
            seed: 42,
            characterPrompts: [character],
            autoCharacterPositions: true
        )

        app.generate.emitProducedImages(
            [GeneratedImage(data: Data([0x01, 0x02, 0x03]), seed: 987_654, format: .png)],
            usedParams: sourceParams,
            stylePresetPrompt: nil
        )

        let record = try #require(app.gallery.records.first)
        app.selectedTab = .gallery
        app.applySameStyleFromGallery(record)

        #expect(app.selectedTab == .generate)
        #expect(app.generate.params.model == .v45Full)
        #expect(app.generate.params.prompt == "sunlit classroom")
        #expect(app.generate.params.negativePrompt == "monochrome")
        #expect(app.generate.params.qualityToggle == false)
        #expect(app.generate.params.ucPreset == .light)
        #expect(app.generate.params.resolution == .largeLandscape)
        #expect(app.generate.params.steps == 34)
        #expect(app.generate.params.scale == 6.2)
        #expect(app.generate.params.cfgRescale == 0.25)
        #expect(app.generate.params.sampler == .dpmpp2M)
        #expect(app.generate.params.noiseSchedule == .exponential)
        #expect(app.generate.params.seed == 987_654)
        #expect(app.generate.params.characterPrompts == [character])
        #expect(app.generate.params.autoCharacterPositions == true)
        #expect(app.generate.params.img2img == nil)
    }

    @Test("组合根以内联临时依赖初始化后，生图入库、收藏与删除依然安全持有 ModelContainer")
    func inlineDependenciesRetainModelContainer() throws {
        let app = AppModel(dependencies: .preview())
        let params = ImageGenerationParams(model: .v45Full, prompt: "moonlit shrine")

        app.generate.acceptProducedImages(
            [GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47]), seed: 77, format: .png)],
            usedParams: params
        )

        let record = try #require(app.gallery.records.first)
        #expect(record.prompt == "moonlit shrine")

        app.gallery.toggleFavorite(record)
        #expect(app.gallery.records.first?.isFavorite == true)

        app.gallery.deleteRecords(ids: [record.id])
        #expect(app.gallery.records.isEmpty)
    }

    @Test("图库支持自定义标签添加、去重、筛选、搜索与移除")
    func customTagsLifecycleAndFiltering() async throws {
        let model = TestModelFactory.makeGalleryModel()
        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([1, 2]), format: .png),
                GeneratedImage(data: Data([3, 4]), format: .png),
            ],
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl")
        )
        let first = try #require(model.records.first)
        model.addCustomTag("#厚涂 ", to: first)
        model.addCustomTag("厚涂", to: first)
        model.addCustomTag("夜景", to: first)

        #expect(first.customTags == ["厚涂", "夜景"])
        #expect(model.allCustomTags == ["厚涂", "夜景"])

        model.toggleCustomTagFilter("厚涂")
        #expect(model.filteredRecords.count == 1)
        #expect(model.filteredRecords.first?.id == first.id)

        model.toggleCustomTagFilter("厚涂")
        #expect(model.filteredRecords.count == 2)

        model.searchText = "夜景"
        await model.applySearchNow()
        #expect(model.filteredRecords.count == 1)
        model.searchText = ""

        model.toggleCustomTagFilter("夜景")
        model.removeCustomTag("夜景", from: first)
        #expect(model.selectedCustomTags.isEmpty)
        #expect(model.allCustomTags == ["厚涂"])
    }

    @Test("参考 Pixcall 的三态非破坏性批量打标、多标签叠加筛选、复制粘贴与重命名合并")
    func pixcallBatchTaggingMultiFilterCopyPasteAndMerge() throws {
        let model = TestModelFactory.makeGalleryModel()
        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([1, 2]), format: .png),
                GeneratedImage(data: Data([3, 4]), format: .png),
                GeneratedImage(data: Data([5, 6]), format: .png),
            ],
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl, silver hair")
        )
        let first = try #require(model.records.first)
        let second = model.records[1]
        let third = model.records[2]

        model.addCustomTag("角色A", to: first)
        model.addCustomTag("夜景", to: first)
        model.addCustomTag("角色B", to: second)

        let batchIDs: Set<UUID> = [first.id, second.id]
        let beforeSummaries = model.tagSummaries(for: batchIDs)
        let nightSummary = try #require(beforeSummaries.first { $0.name == "夜景" })
        #expect(nightSummary.selectionState == .partial)
        #expect(nightSummary.totalCount == 1)

        // 点击半选标签「夜景」应补齐到所有选中项，且不抹掉各自的「角色A / 角色B」
        model.toggleBatchTag("夜景", for: batchIDs)
        #expect(first.customTags.contains("角色A"))
        #expect(second.customTags.contains("角色B"))
        #expect(first.customTags.contains("夜景"))
        #expect(second.customTags.contains("夜景"))
        #expect(model.tagSummaries(for: batchIDs).first { $0.name == "夜景" }?.selectionState == .all)

        // 再次点击全选标签「夜景」从全部选中项移除
        model.toggleBatchTag("夜景", for: batchIDs)
        #expect(!first.customTags.contains("夜景"))
        #expect(!second.customTags.contains("夜景"))

        // 复制标签并批量粘贴至第三张作品
        model.addBatchTag("厚涂", to: [first.id])
        model.copyTags(from: first)
        model.pasteCopiedTags(to: [third.id])
        #expect(Set(third.customTags) == Set(["角色A", "厚涂"]))

        // 多标签 AND 叠加筛选
        model.toggleCustomTagFilter("角色A")
        model.toggleCustomTagFilter("厚涂")
        #expect(Set(model.filteredRecords.map(\.id)) == Set([first.id, third.id]))

        // 重命名到已存在标签名时自动合并去重
        model.renameOrMergeCustomTag(from: "角色B", to: "角色A")
        #expect(second.customTags == ["角色A"])
        #expect(!model.allCustomTags.contains("角色B"))

        // 全局删除标签
        model.deleteCustomTagGlobally("厚涂")
        #expect(!model.allCustomTags.contains("厚涂"))
        #expect(!model.selectedCustomTags.contains("厚涂"))
    }

    @Test("图库内置搜索支持通过本地 Danbooru 词库用中文反查英文提示词作品")
    func bilingualChineseToEnglishGallerySearch() async throws {
        let model = TestModelFactory.makeGalleryModel(
            tagCatalog: InMemoryTagCatalogRepository.previewSample()
        )
        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([1, 2]), format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl, serafuku, school uniform")
        )
        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([3, 4]), format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "1boy, jacket")
        )

        model.searchText = "水手服"
        await model.refreshSearchCatalogMatchesNow()
        #expect(model.filteredRecords.count == 1)
        #expect(model.filteredRecords.first?.prompt.contains("serafuku") == true)
    }

    @Test("原地删除单张作品同步更新缓存 filteredItems 并清理选中与预览引用")
    func inPlaceDeletionUpdatesCachedItemsCleanly() throws {
        let model = TestModelFactory.makeGalleryModel()
        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([1, 2]), format: .png),
                GeneratedImage(data: Data([3, 4]), format: .png),
            ],
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl")
        )
        #expect(model.filteredItems.count == 2)

        let deletedID = try #require(model.filteredItems.first?.id)
        let keptID = model.filteredItems[1].id
        model.viewerRecordID = deletedID
        model.toggleSelection(for: deletedID)

        model.deleteRecords(ids: [deletedID])
        #expect(model.filteredItems.map(\.id) == [keptID])
        #expect(!model.selectedIDs.contains(deletedID))
        #expect(model.viewerRecordID == keptID)
    }

    @Test("支持在无作品引用时独立新建标签，并同步持久化、去重、重命名与全局删除")
    func standaloneCustomTagsLifecycleAndPersistence() throws {
        let suiteName = "com.incohua.novelnative.tests.standaloneTags.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = TestModelFactory.makeGalleryModel(userDefaults: defaults)

        model.createCustomTag("  #草稿  ")
        model.createCustomTag("草稿")
        model.createCustomTag("   ")
        model.createCustomTag("###")
        model.createCustomTag("StyleA")
        model.createCustomTag("stylea")

        #expect(Set(model.allCustomTags) == Set(["StyleA", "草稿"]))
        #expect(model.allCustomTags.count == 2)
        #expect(model.customTagCount(for: "草稿") == 0)
        #expect(model.tagSummaries(for: []).first { $0.name == "草稿" }?.totalCount == 0)

        let reloaded = TestModelFactory.makeGalleryModel(userDefaults: defaults)
        reloaded.load()
        #expect(Set(reloaded.allCustomTags) == Set(["StyleA", "草稿"]))

        reloaded.renameOrMergeCustomTag(from: "草稿", to: "精选草稿")
        #expect(Set(reloaded.allCustomTags) == Set(["StyleA", "精选草稿"]))
        #expect(reloaded.customTagCount(for: "精选草稿") == 0)

        // 将 0 引用独立标签按大小写不敏感合并到已有标签，同时保留筛选选中态
        reloaded.toggleCustomTagFilter("精选草稿")
        reloaded.renameOrMergeCustomTag(from: "精选草稿", to: "stylea")
        #expect(reloaded.allCustomTags == ["StyleA"])
        #expect(reloaded.selectedCustomTags == ["StyleA"])

        reloaded.createCustomTag("待删标签")
        #expect(Set(reloaded.allCustomTags) == Set(["StyleA", "待删标签"]))

        reloaded.deleteCustomTagGlobally("待删标签")
        #expect(reloaded.allCustomTags == ["StyleA"])

        let persisted = TestModelFactory.makeGalleryModel(userDefaults: defaults)
        #expect(persisted.allCustomTags == ["StyleA"])
    }

    @Test("网格双指缩放档位正确映射 iPhone/iPad 自适应列数与捏合步进阈值")
    func gridZoomLevelColumnMappingAndPinchStepping() throws {
        // iPhone 窄屏：1 / 3 / 5 列
        #expect(GalleryGridZoomLevel.large.columnCount(for: 390) == 1)
        #expect(GalleryGridZoomLevel.standard.columnCount(for: 390) == 3)
        #expect(GalleryGridZoomLevel.compact.columnCount(for: 390) == 5)

        // iPad 竖屏（768 / 834pt）：2 / 4 / 7 列，且横屏宽幅严格递增
        #expect(GalleryGridZoomLevel.large.columnCount(for: 768) == 2)
        #expect(GalleryGridZoomLevel.standard.columnCount(for: 768) == 4)
        #expect(GalleryGridZoomLevel.compact.columnCount(for: 768) == 7)
        #expect(
            GalleryGridZoomLevel.large.columnCount(for: 1194)
                < GalleryGridZoomLevel.standard.columnCount(for: 1194)
        )
        #expect(
            GalleryGridZoomLevel.standard.columnCount(for: 1194)
                < GalleryGridZoomLevel.compact.columnCount(for: 1194)
        )

        // 双指缩放步进与边界钳制
        #expect(GalleryGridZoomLevel.standard.stepped(forPinchScale: 1.05) == nil)
        #expect(GalleryGridZoomLevel.standard.stepped(forPinchScale: 0.90) == nil)
        #expect(GalleryGridZoomLevel.standard.stepped(forPinchScale: 1.30) == .large)
        #expect(GalleryGridZoomLevel.standard.stepped(forPinchScale: 0.72) == .compact)
        #expect(GalleryGridZoomLevel.large.stepped(forPinchScale: 1.50) == nil)
        #expect(GalleryGridZoomLevel.compact.stepped(forPinchScale: 0.50) == nil)
        #expect(GalleryGridZoomLevel.compact.zoomedIn == .standard)
        #expect(GalleryGridZoomLevel.large.zoomedOut == .standard)

        let model = TestModelFactory.makeGalleryModel()
        #expect(model.gridZoomLevel == .standard)
        model.setGridZoomLevel(.compact)
        #expect(model.gridZoomLevel == .compact)
        model.setGridZoomLevel(.large)
        #expect(model.gridZoomLevel == .large)
    }

    @Test("顶栏副标题日期范围按同天、同月、跨月与跨年输出准确的中文文案")
    func visibleDateRangeTitleFormatting() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        calendar.locale = Locale(identifier: "zh_Hans")

        func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour)))
        }
        func title(_ from: Date, _ to: Date, now: Date) -> String {
            galleryDateRangeTitle(from...to, calendar: calendar, now: now)
        }

        let now = try makeDate(year: 2026, month: 12, day: 3)
        let sep = " – "

        // 同一天：今天 / 昨天 / 当年日期 / 往年日期（同一天内早晚时刻不影响）
        #expect(
            title(
                try makeDate(year: 2026, month: 12, day: 3, hour: 1),
                try makeDate(year: 2026, month: 12, day: 3, hour: 23), now: now) == String(localized: "今天"))
        #expect(
            title(try makeDate(year: 2026, month: 12, day: 2), try makeDate(year: 2026, month: 12, day: 2), now: now)
                == String(localized: "昨天"))
        #expect(
            title(try makeDate(year: 2026, month: 10, day: 9), try makeDate(year: 2026, month: 10, day: 9), now: now)
                == String(localized: "\("10")月\("9")日"))
        #expect(
            title(try makeDate(year: 2025, month: 11, day: 15), try makeDate(year: 2025, month: 11, day: 15), now: now)
                == String(localized: "\("2025")年\("11")月\("15")日"))

        // 同月跨日、跨月、跨年；范围内包含今天时仍使用日期而非「今天」
        #expect(
            title(try makeDate(year: 2026, month: 12, day: 1), try makeDate(year: 2026, month: 12, day: 3), now: now)
                == String(localized: "\("12")月\("1")日") + sep + String(localized: "\("3")日"))
        #expect(
            title(try makeDate(year: 2026, month: 11, day: 28), try makeDate(year: 2026, month: 12, day: 3), now: now)
                == String(localized: "\("11")月\("28")日") + sep + String(localized: "\("12")月\("3")日"))
        #expect(
            title(try makeDate(year: 2025, month: 12, day: 28), try makeDate(year: 2026, month: 1, day: 2), now: now)
                == String(localized: "\("2025")年\("12")月\("28")日") + sep
                + String(localized: "\("2026")年\("1")月\("2")日"))
        // 往年同一年内跨月：仅起点带年份
        #expect(
            title(try makeDate(year: 2025, month: 10, day: 3), try makeDate(year: 2025, month: 11, day: 15), now: now)
                == String(localized: "\("2025")年\("10")月\("3")日") + sep + String(localized: "\("11")月\("15")日"))
        // 往年的同月范围带年份
        #expect(
            title(try makeDate(year: 2025, month: 11, day: 3), try makeDate(year: 2025, month: 11, day: 15), now: now)
                == String(localized: "\("2025")年\("11")月\("3")日") + sep + String(localized: "\("15")日"))
    }

    @Test("多选态横滑连续范围勾选支持正向扩展、回拉干净收缩、跨锚点反转与取消勾选")
    func dragRangeSelectionSelectDeselectAndReversal() throws {
        let model = TestModelFactory.makeGalleryModel()
        model.ingestGeneratedImages(
            (0..<6).map { index in
                GeneratedImage(data: Data([UInt8(index + 1), 0x42]), format: .png)
            },
            params: ImageGenerationParams(model: .v45Full, prompt: "range select sample")
        )

        let ids = model.filteredItems.map(\.id)
        #expect(ids.count == 6)

        model.enterSelectionMode()
        // 预先勾选首尾两项，验证拖拽范围操作不会破坏区间外的既有选择
        model.selectedIDs = [ids[0], ids[5]]
        let selectBaseline = model.selectedIDs

        // 从未选中的 ids[2] 向右滑到 ids[4]：选中 [2...4]，保留 0 和 5
        #expect(
            model.applySelectionRange(
                from: ids[2],
                to: ids[4],
                baselineSelection: selectBaseline,
                selecting: true
            )
        )
        #expect(model.selectedIDs == Set([ids[0], ids[2], ids[3], ids[4], ids[5]]))

        // 重复停留在 ids[4] 返回 false，不触发无效状态抖动
        #expect(
            !model.applySelectionRange(
                from: ids[2],
                to: ids[4],
                baselineSelection: selectBaseline,
                selecting: true
            )
        )

        // 回拉收缩到 ids[3]：ids[4] 被干净移除，无残留项
        #expect(
            model.applySelectionRange(
                from: ids[2],
                to: ids[3],
                baselineSelection: selectBaseline,
                selecting: true
            )
        )
        #expect(model.selectedIDs == Set([ids[0], ids[2], ids[3], ids[5]]))

        // 反向越过锚点滑到 ids[1]：区间变为 [1...2]，ids[3] 干净恢复未选
        #expect(
            model.applySelectionRange(
                from: ids[2],
                to: ids[1],
                baselineSelection: selectBaseline,
                selecting: true
            )
        )
        #expect(model.selectedIDs == Set([ids[0], ids[1], ids[2], ids[5]]))

        // 取消勾选模式：全选后从已选中的 ids[4] 滑到 ids[1]，取消 [1...4]
        model.selectedIDs = Set(ids)
        let deselectBaseline = model.selectedIDs
        #expect(
            model.applySelectionRange(
                from: ids[4],
                to: ids[1],
                baselineSelection: deselectBaseline,
                selecting: false
            )
        )
        #expect(model.selectedIDs == Set([ids[0], ids[5]]))

        // 取消勾选回拉到 ids[3]：ids[1]、ids[2] 干净恢复回基线的已选状态
        #expect(
            model.applySelectionRange(
                from: ids[4],
                to: ids[3],
                baselineSelection: deselectBaseline,
                selecting: false
            )
        )
        #expect(model.selectedIDs == Set([ids[0], ids[1], ids[2], ids[5]]))

        // 无效 ID 安全忽略且返回 false
        #expect(
            !model.applySelectionRange(
                from: UUID(),
                to: ids[1],
                baselineSelection: deselectBaseline,
                selecting: true
            )
        )
    }

    @Test("AppModel 启动不触发图库同步全量 fetch，loadIfNeeded 按需加载且排除 snapshotData 后仍可按需解码快照")
    func lazyLoadingAndOnDemandSnapshotFault() throws {
        let container = AppDependencies.makeModelContainer(inMemory: true)
        let seedModel = TestModelFactory.makeGalleryModel(modelContainer: container)
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, starlight",
            negativePrompt: "lowres",
            steps: 32
        )
        seedModel.ingestGeneratedImages(
            [GeneratedImage(data: Data([1, 2, 3]), seed: 4242, format: .png)],
            params: params,
            stylePresetPrompt: "painterly"
        )

        let dependencies = AppDependencies.preview(modelContainer: container)
        let app = AppModel(dependencies: dependencies)
        #expect(!app.gallery.hasLoaded)
        #expect(app.gallery.records.isEmpty)

        app.gallery.loadIfNeeded()
        #expect(app.gallery.hasLoaded)
        #expect(app.gallery.records.count == 1)

        let loadedRecord = try #require(app.gallery.records.first)
        #expect(app.gallery.record(for: loadedRecord.id)?.id == loadedRecord.id)

        let snapshot = app.gallery.decodedSnapshot(for: loadedRecord)
        #expect(snapshot.prompt == "1girl, starlight")
        #expect(snapshot.steps == 32)
        #expect(snapshot.seed == 4242)
        #expect(snapshot.stylePresetPrompt == "painterly")
    }

    @Test("搜索输入走防抖与后台过滤，快速连续输入自动取消前序任务，清空立即恢复")
    func searchDebounceCancellationAndInstantClear() async throws {
        let model = TestModelFactory.makeGalleryModel()
        model.searchDebounceDuration = .milliseconds(40)
        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([1]), format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "alpha sunrise")
        )
        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([2]), format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "beta twilight")
        )
        #expect(model.filteredRecords.count == 2)

        // 快速连续输入：同步赋值不立即过滤，前序任务应被取消
        model.searchText = "alpha"
        #expect(model.filteredRecords.count == 2)
        model.searchText = "twilight"

        try await Task.sleep(for: .milliseconds(120))
        #expect(model.filteredRecords.count == 1)
        #expect(model.filteredRecords.first?.prompt == "beta twilight")

        // 清空搜索词无需防抖，立即恢复全量
        model.searchText = ""
        #expect(model.filteredRecords.count == 2)
    }

    @Test("磁盘异步入库与未加载态下批量清空全部记录均正确落盘与清理")
    func asyncDiskIngestAndBatchDeleteWithoutPreload() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "GalleryOffMainTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let diskStore = ApplicationSupportImageFileStore(directoryURL: tempDir)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let container = AppDependencies.makeModelContainer(inMemory: true)
        let model = TestModelFactory.makeGalleryModel(modelContainer: container, imageFiles: diskStore)

        let params = ImageGenerationParams(model: .v45Full, prompt: "ocean breeze")
        await model.ingestGeneratedImagesAsync(
            [
                GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47, 0x10]), seed: 77, format: .png),
                GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47, 0x20]), seed: 88, format: .png),
            ],
            params: params,
            resolvedDimensions: [(width: 832, height: 1216), (width: 1024, height: 1024)]
        )

        #expect(model.records.count == 2)
        #expect(try diskStore.totalAllocatedBytes() == 10)
        #expect(model.records.contains { $0.width == 1024 && $0.height == 1024 })

        // 新建未 load() 的 GalleryModel 实例，直接 deleteAllRecords 也应通过批量删除清空 SwiftData
        let coldModel = TestModelFactory.makeGalleryModel(modelContainer: container, imageFiles: diskStore)
        #expect(!coldModel.hasLoaded)
        coldModel.deleteAllRecords()

        let verifyModel = TestModelFactory.makeGalleryModel(modelContainer: container, imageFiles: diskStore)
        verifyModel.load()
        #expect(verifyModel.records.isEmpty)
    }

    @Test(
        "增量更新在随机增删改收藏标签、筛选与排序方向切换序列下与全量重建结果完全一致",
        arguments: [GallerySortOrder.newestFirst, .oldestFirst]
    )
    func incrementalUpdateMatchesFullRebuildUnderRandomOperations(initialSortOrder: GallerySortOrder) async throws {
        let model = TestModelFactory.makeGalleryModel()
        model.setSortOrder(initialSortOrder)
        let tagPool = ["厚涂", "夜景", "赛博", "人像", "草图", "精选"]

        // 确定性伪随机数生成器，保证每次回归可复现
        var rngState: UInt64 = 0x2026_1203_CAFE_BABE
        func nextRandom(_ upperBound: Int) -> Int {
            let multiplier: UInt64 = 6_364_136_223_846_793_005
            let increment: UInt64 = 1_442_695_040_888_963_407
            rngState = rngState &* multiplier &+ increment
            let bound = UInt64(max(1, upperBound))
            return Int((rngState >> 33) % bound)
        }

        func assertMatchesFullRebuild(step: Int) {
            let expected = model.computeFullRebuildComparisonSnapshot()
            #expect(model.filteredItems == expected.filteredItems, "step \(step): filteredItems mismatch")
            #expect(
                model.filteredRecords.map(\.id) == expected.filteredItems.map(\.id),
                "step \(step): filteredRecords order mismatch"
            )
            let dates = model.filteredItems.map(\.createdAt)
            let isOrdered = zip(dates, dates.dropFirst()).allSatisfy { earlier, later in
                model.displayPreferences.sortOrder == .newestFirst ? earlier >= later : earlier <= later
            }
            #expect(isOrdered, "step \(step): filteredItems 未按排序方向有序")
            #expect(model.customTagCounts == expected.customTagCounts, "step \(step): customTagCounts mismatch")
            #expect(model.allCustomTags == expected.allCustomTags, "step \(step): allCustomTags mismatch")
        }

        // 相邻两次入库间隔 3ms，避免批内 1ms 步进的时间戳与上一批重叠，让 createdAt 严格有序
        func ingestSpaced(_ images: [GeneratedImage], prompt: String) async throws {
            try await Task.sleep(for: .milliseconds(3))
            model.ingestGeneratedImages(
                images,
                params: ImageGenerationParams(model: .v45Full, prompt: prompt)
            )
        }

        // 先灌入 12 条初始记录
        for idx in 0..<12 {
            try await ingestSpaced(
                [GeneratedImage(data: Data([UInt8(idx + 1)]), seed: idx, format: .png)],
                prompt: "seed_prompt_\(idx)"
            )
        }
        assertMatchesFullRebuild(step: 0)

        for step in 1...120 {
            let op = nextRandom(10)
            switch op {
            case 0, 1:
                // 新增 1–2 张
                let count = 1 + nextRandom(2)
                var images: [GeneratedImage] = []
                for offset in 0..<count {
                    let byte = UInt8((step + offset) % 250 + 1)
                    images.append(
                        GeneratedImage(data: Data([byte]), seed: step * 10 + offset, format: .png)
                    )
                }
                try await ingestSpaced(images, prompt: "gen_\(step)")
            case 2, 3:
                // 单条收藏切换（检查全量态不递增 structureVersion）
                if !model.records.isEmpty {
                    let target = model.records[nextRandom(model.records.count)]
                    let prevStructure = model.gridStructureVersion
                    let prevContent = model.gridContentMutationVersion
                    model.toggleFavorite(target)
                    if model.selectedFilter == .all && model.filteredItems.contains(where: { $0.id == target.id }) {
                        let expectedContentVersion = prevContent &+ 1
                        #expect(model.gridStructureVersion == prevStructure)
                        #expect(model.gridContentMutationVersion == expectedContentVersion)
                        #expect(model.lastMutatedItemIDs == [target.id])
                    }
                }
            case 4:
                // 单条或批量打标
                if !model.records.isEmpty {
                    let tag = tagPool[nextRandom(tagPool.count)]
                    let count = min(model.records.count, 1 + nextRandom(3))
                    var ids: Set<UUID> = []
                    for _ in 0..<count {
                        ids.insert(model.records[nextRandom(model.records.count)].id)
                    }
                    model.addBatchTag(tag, to: ids)
                }
            case 5:
                // 单条或批量移除标签
                if !model.records.isEmpty {
                    let tag = tagPool[nextRandom(tagPool.count)]
                    let target = model.records[nextRandom(model.records.count)]
                    model.removeCustomTag(tag, from: target)
                }
            case 6:
                // 删除 1–2 条记录
                if model.records.count > 3 {
                    let count = 1 + nextRandom(2)
                    var ids: Set<UUID> = []
                    for _ in 0..<count {
                        ids.insert(model.records[nextRandom(model.records.count)].id)
                    }
                    model.deleteRecords(ids: ids)
                }
            case 7:
                // 切换收藏筛选
                model.selectedFilter = (model.selectedFilter == .all) ? .favorites : .all
            case 8:
                // 切换标签筛选或创建孤立标签
                let tag = tagPool[nextRandom(tagPool.count)]
                if nextRandom(2) == 0 {
                    model.createCustomTag(tag)
                } else {
                    model.toggleCustomTagFilter(tag)
                }
            default:
                // 随机切换排序方向
                model.setSortOrder(nextRandom(2) == 0 ? .newestFirst : .oldestFirst)
            }

            assertMatchesFullRebuild(step: step)
        }
    }

    @Test("排序方向与网格样式偏好写入 UserDefaults，重建 Model 后保持；未知取值回落默认")
    func displayPreferencesPersistAndFallBack() throws {
        let suiteName = "GalleryModelTests.displayPreferences.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = TestModelFactory.makeGalleryModel(userDefaults: defaults)
        #expect(model.displayPreferences.sortOrder == .newestFirst)
        #expect(model.displayPreferences.gridStyle == .square)

        model.setSortOrder(.oldestFirst)
        model.setGridStyle(.aspect)
        #expect(defaults.string(forKey: "gallery.sortOrder") == "oldestFirst")
        #expect(defaults.string(forKey: "gallery.gridStyle") == "aspect")

        let reloaded = TestModelFactory.makeGalleryModel(userDefaults: defaults)
        #expect(reloaded.displayPreferences.sortOrder == .oldestFirst)
        #expect(reloaded.displayPreferences.gridStyle == .aspect)

        defaults.set("bogus", forKey: "gallery.sortOrder")
        defaults.set("bogus", forKey: "gallery.gridStyle")
        let fallback = TestModelFactory.makeGalleryModel(userDefaults: defaults)
        #expect(fallback.displayPreferences.sortOrder == .newestFirst)
        #expect(fallback.displayPreferences.gridStyle == .square)
    }

    @Test("切换排序方向整体反转展示列表并递增结构版本，新图在两种方向下分别落在头部与尾部")
    func sortOrderReversesListAndInsertsNewImagesAtCorrectEnd() async throws {
        let model = TestModelFactory.makeGalleryModel()
        for index in 0..<4 {
            model.ingestGeneratedImages(
                [GeneratedImage(data: Data([UInt8(index + 1)]), seed: index, format: .png)],
                params: ImageGenerationParams(model: .v45Full, prompt: "order_\(index)")
            )
            try await Task.sleep(for: .milliseconds(2))
        }
        let newestFirstIDs = model.filteredItems.map(\.id)
        #expect(newestFirstIDs.count == 4)
        #expect(model.filteredRecords.map(\.id) == newestFirstIDs)

        let structureBefore = model.gridStructureVersion
        model.setSortOrder(.oldestFirst)
        #expect(model.filteredItems.map(\.id) == newestFirstIDs.reversed())
        #expect(model.filteredRecords.map(\.id) == newestFirstIDs.reversed())
        #expect(model.gridStructureVersion > structureBefore)

        // 重复设置同一方向不产生结构变更
        let structureAfter = model.gridStructureVersion
        model.setSortOrder(.oldestFirst)
        #expect(model.gridStructureVersion == structureAfter)

        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([99]), seed: 99, format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "order_new")
        )
        let newest = try #require(model.records.first)
        #expect(model.filteredItems.last?.id == newest.id)
        #expect(model.filteredItems.first?.id == newestFirstIDs.last)

        model.setSortOrder(.newestFirst)
        #expect(model.filteredItems.first?.id == newest.id)
    }

    @Test(
        "同一时间戳的并列记录经增量插入后，在两种排序方向下都与全量重建顺序一致",
        arguments: [GallerySortOrder.newestFirst, .oldestFirst]
    )
    func incrementalInsertionWithTiedTimestampsMatchesFullRebuild(sortOrder: GallerySortOrder) throws {
        let container = AppDependencies.makeModelContainer(inMemory: true)
        let tied = Date(timeIntervalSince1970: 1_800_000_000)
        var ids: [UUID] = []
        for index in 0..<6 {
            let record = GalleryRecord(
                createdAt: index < 5 ? tied : tied.addingTimeInterval(-60),
                fileName: "tied_\(index).png",
                formatRawValue: "png",
                width: 832,
                height: 1216,
                modelIdentifier: "nai-diffusion-4-5-full",
                prompt: "tied_\(index)",
                negativePrompt: "",
                snapshotData: Data()
            )
            container.mainContext.insert(record)
            ids.append(record.id)
        }
        try container.mainContext.save()

        let model = TestModelFactory.makeGalleryModel(modelContainer: container)
        model.setSortOrder(sortOrder)
        model.load()
        model.selectedFilter = .favorites
        #expect(model.filteredItems.isEmpty)

        // 以打乱的顺序逐条「收藏」，每条都经增量路径插入到仅收藏可见集中
        for position in [3, 0, 5, 2, 4, 1] {
            model.toggleFavorite(id: ids[position])
            let expected = model.computeFullRebuildComparisonSnapshot()
            #expect(model.filteredItems == expected.filteredItems)
            #expect(model.filteredRecords.map(\.id) == expected.filteredItems.map(\.id))
        }
        #expect(model.filteredItems.count == 6)
    }

    @Test("标签行最近使用在前其余按字母序，最近使用持久化、超限截断并随删除同步")
    func recentTagsOrderingPersistenceAndLimit() throws {
        let suiteName = "com.incohua.novelnative.tests.recent-tags.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let modelContainer = AppDependencies.makeModelContainer(inMemory: true)
        let model = TestModelFactory.makeGalleryModel(modelContainer: modelContainer, userDefaults: defaults)
        model.ingestGeneratedImages(
            [GeneratedImage(data: Data([1, 2]), format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl")
        )
        let first = try #require(model.records.first)
        model.addCustomTag("B", to: first)
        model.addCustomTag("A", to: first)
        model.addCustomTag("D", to: first)
        model.createCustomTag("C")

        // 最近使用：C（新建）> D > A > B；全部标签字母序：A B C D
        #expect(model.recentCustomTags == ["C", "D", "A", "B"])
        #expect(model.filterStripTags == ["C", "D", "A", "B"])

        // 重新构建 Model 后读回持久化顺序；未被使用过的标签排在最近使用之后
        let reloaded = TestModelFactory.makeGalleryModel(modelContainer: modelContainer, userDefaults: defaults)
        reloaded.load()
        #expect(reloaded.recentCustomTags == ["C", "D", "A", "B"])
        reloaded.createCustomTag("Z")
        reloaded.deleteCustomTagGlobally("Z")
        #expect(!reloaded.recentCustomTags.contains("Z"))
        #expect(defaults.stringArray(forKey: GalleryModel.recentTagsDefaultsKey) == ["C", "D", "A", "B"])

        // 已不存在的最近标签不出现在标签行
        reloaded.deleteCustomTagGlobally("D")
        #expect(reloaded.filterStripTags == ["C", "A", "B"])

        // 上限 50 条，最新在前
        for index in 0..<60 {
            reloaded.createCustomTag("T\(index)")
        }
        #expect(reloaded.recentCustomTags.count == GalleryModel.recentTagsLimit)
        #expect(reloaded.recentCustomTags.first == "T59")
        #expect(defaults.stringArray(forKey: GalleryModel.recentTagsDefaultsKey)?.count == GalleryModel.recentTagsLimit)
    }

    @Test("空选择保存相册不误触发成功或失败触觉反馈计数")
    func emptyPhotoSaveDoesNotIncrementFeedbackCounts() async {
        let modelContainer = AppDependencies.makeModelContainer(inMemory: true)
        let model = TestModelFactory.makeGalleryModel(modelContainer: modelContainer)
        model.load()

        #expect(model.photoSaveSuccessFeedbackCount == 0)
        #expect(model.photoSaveErrorFeedbackCount == 0)

        await model.saveSelectedToPhotos()
        await model.saveRecordsToPhotos(ids: [UUID()])

        #expect(model.photoSaveSuccessFeedbackCount == 0)
        #expect(model.photoSaveErrorFeedbackCount == 0)
    }

    @Test("清空图库递增代次拦截在途异步写盘并清理过期磁盘文件，且单一路径清零存储计数")
    func clearGalleryAbortsInFlightDiskIngestAndResetsStorageCleanly() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(
            path: "GalleryClearGenerationTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        let diskStore = ApplicationSupportImageFileStore(directoryURL: dir)
        let container = AppDependencies.makeModelContainer(inMemory: true)
        let gallery = TestModelFactory.makeGalleryModel(modelContainer: container, imageFiles: diskStore)
        let settings = TestModelFactory.makeSettingsModel(imageFiles: diskStore)
        settings.onClearGalleryStorage = {
            gallery.deleteAllRecords()
        }
        gallery.onStorageMutated = {
            settings.reloadStorageUsage()
        }

        // 先落盘一张图
        let initialIDs = await gallery.ingestGeneratedImagesAsync(
            [GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02]), format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "first")
        )
        #expect(initialIDs.count == 1)
        #expect(gallery.records.count == 1)

        // 发起异步写盘的同时立刻触发清空图库
        gallery.ingestGeneratedImages(
            [GeneratedImage(data: Data(repeating: 0xAB, count: 65_536), format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "stale-in-flight")
        )
        settings.clearGalleryStorage()

        // 等待所有后台异步写盘、清空与容量重算任务完全收敛后再断言，杜绝提前跳出循环导致的时序竞态
        for _ in 0..<200 {
            let bytes = (try? diskStore.totalAllocatedBytes()) ?? -1
            if gallery.pendingDiskOperationCount == 0
                && !settings.hasPendingStorageUsageReload
                && bytes == 0
                && settings.storageBytes == 0
                && gallery.records.isEmpty
            {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(gallery.pendingDiskOperationCount == 0)
        #expect(!settings.hasPendingStorageUsageReload)
        #expect(gallery.records.isEmpty)
        #expect(settings.errorMessage == nil)
        #expect(settings.storageBytes == 0)
        #expect((try? diskStore.totalAllocatedBytes()) == 0)

        // 再次幂等调用 removeAllImages 不抛错
        try diskStore.removeAllImages()
    }

    @Test("图库完整记录画风配方归属、支持详情按配方索引与名称搜索，且放大与撤销删图均保留归属")
    func recipeAttributionIndexingSearchUpscaleAndUndo() async throws {
        let app = TestModelFactory.makeAppModel()
        app.gallery.load()

        let recipeA = StylePreset(name: "水彩淡彩", positivePrompt: "watercolor, soft light")
        let recipeB = StylePreset(name: "赛博霓虹", positivePrompt: "cyberpunk, neon")
        app.generate.saveStylePreset(recipeA, activate: true)
        app.generate.saveStylePreset(recipeB, activate: false)

        // 1. 单配方生图写入配方归属
        app.generate.acceptProducedImages(
            [GeneratedImage(data: Data([1, 2, 3]), seed: 101, format: .png)],
            usedParams: ImageGenerationParams(model: .v45Full, prompt: "1girl, watercolor, soft light")
        )
        // 2. 双配方对比或显式发射分别归属各自配方
        app.generate.emitProducedImages(
            [GeneratedImage(data: Data([4, 5, 6]), seed: 202, format: .png)],
            usedParams: ImageGenerationParams(model: .v45Full, prompt: "1girl, cyberpunk, neon"),
            stylePresetID: recipeB.id,
            stylePresetName: recipeB.name,
            stylePresetPrompt: recipeB.positivePrompt
        )
        // 3. 无配方生图不附带归属
        app.generate.clearStylePreset()
        app.generate.acceptProducedImages(
            [GeneratedImage(data: Data([7, 8, 9]), seed: 303, format: .png)],
            usedParams: ImageGenerationParams(model: .v45Full, prompt: "1boy, monochrome")
        )

        #expect(app.gallery.records.count == 3)
        let recordA = try #require(app.gallery.records.first { $0.stylePresetID == recipeA.id })
        let recordB = try #require(app.gallery.records.first { $0.stylePresetID == recipeB.id })
        let recordNone = try #require(app.gallery.records.first { $0.stylePresetID == nil })

        let snapshotA = app.gallery.decodedSnapshot(for: recordA)
        #expect(snapshotA.stylePresetID == recipeA.id)
        #expect(snapshotA.stylePresetName == "水彩淡彩")
        #expect(
            app.gallery.effectiveRecipeAttribution(for: recordA, snapshot: snapshotA)
                == GalleryRecipeFilter(id: recipeA.id, name: "水彩淡彩")
        )
        #expect(app.gallery.effectiveRecipeAttribution(for: recordNone) == nil)

        // 4. 本地放大继承源图配方归属
        let upscaledID = app.gallery.ingestLocalUpscaledImage(
            LocalUpscaleOutput(
                imageData: Data([10, 11, 12]),
                width: 1_664,
                height: 2_432,
                format: .png
            ),
            sourceRecord: recordA
        )
        let upscaledRecord = try #require(app.gallery.record(for: upscaledID))
        #expect(upscaledRecord.stylePresetID == recipeA.id)
        #expect(upscaledRecord.stylePresetName == "水彩淡彩")
        #expect(app.gallery.recipeCount(for: recipeA.id) == 2)

        // 5. 按配方索引仅展示对应配方作品，并可一键清除恢复全部
        app.gallery.selectRecipeFilter(GalleryRecipeFilter(id: recipeA.id, name: recipeA.name))
        #expect(Set(app.gallery.filteredItems.map(\.id)) == Set([recordA.id, upscaledID]))
        app.gallery.clearRecipeFilter()
        #expect(app.gallery.filteredItems.count == 4)

        // 6. 搜索配方名命中对应作品
        app.gallery.searchText = "赛博霓虹"
        await app.gallery.applySearchNow()
        #expect(app.gallery.filteredItems.map(\.id) == [recordB.id])
        app.gallery.searchText = ""
        await app.gallery.applySearchNow()

        // 7. 撤销图库删图完整保留配方归属
        app.gallery.deleteRecordsWithUndo(ids: [recordB.id], autoCommitDelay: nil)
        #expect(app.gallery.record(for: recordB.id) == nil)
        let restoredID = app.gallery.undoPendingDeletion()
        #expect(restoredID == recordB.id)
        let restoredB = try #require(app.gallery.record(for: recordB.id))
        #expect(restoredB.stylePresetID == recipeB.id)
        #expect(restoredB.stylePresetName == "赛博霓虹")
    }

    @Test("重命名与删除配方自动同步或剥离图库配方归属标签（含 5 秒撤销窗口与未懒加载图库），绝不删除图片")
    func recipeRenameAndDeletionCleanUpGalleryAttributionWithoutDeletingImages() throws {
        let app = TestModelFactory.makeAppModel()
        app.gallery.load()

        var recipe = StylePreset(name: "旧水彩", positivePrompt: "watercolor")
        app.generate.saveStylePreset(recipe, activate: true)
        app.generate.acceptProducedImages(
            [GeneratedImage(data: Data([1, 2, 3]), seed: 11, format: .png)],
            usedParams: ImageGenerationParams(model: .v45Full, prompt: "1girl, watercolor")
        )
        let recordID = try #require(app.gallery.records.first?.id)
        app.gallery.selectRecipeFilter(GalleryRecipeFilter(id: recipe.id, name: recipe.name))

        // 重命名配方同步更新图库记录、快照与当前激活的配方筛选名
        recipe.name = "新透明水彩"
        app.generate.saveStylePreset(recipe, activate: true)
        let renamedRecord = try #require(app.gallery.record(for: recordID))
        #expect(renamedRecord.stylePresetName == "新透明水彩")
        #expect(app.gallery.decodedSnapshot(for: renamedRecord).stylePresetName == "新透明水彩")
        #expect(app.gallery.selectedRecipeFilter?.name == "新透明水彩")

        // 可撤销删除窗口期内立即隐藏配方归属并退出该配方筛选，撤销后无损恢复
        app.generate.deleteStylePresetsWithUndo(ids: [recipe.id], autoCommitDelay: nil)
        #expect(app.gallery.selectedRecipeFilter == nil)
        #expect(app.gallery.effectiveRecipeAttribution(for: renamedRecord) == nil)
        #expect(app.gallery.records.count == 1)

        #expect(app.generate.undoPendingRecipeDeletion())
        #expect(
            app.gallery.effectiveRecipeAttribution(for: renamedRecord)
                == GalleryRecipeFilter(id: recipe.id, name: "新透明水彩")
        )

        // 正式提交删除配方后永久移除作品上的配方归属标签，但作品图片、原图文件与提示词完好保留
        app.generate.deleteStylePresetsWithUndo(ids: [recipe.id], autoCommitDelay: nil)
        app.generate.commitPendingRecipeDeletion()
        let cleanedRecord = try #require(app.gallery.record(for: recordID))
        #expect(app.gallery.records.count == 1)
        #expect(cleanedRecord.stylePresetID == nil)
        #expect(cleanedRecord.stylePresetName == nil)
        #expect(cleanedRecord.prompt == "1girl, watercolor")
        let cleanedSnapshot = app.gallery.decodedSnapshot(for: cleanedRecord)
        #expect(cleanedSnapshot.stylePresetID == nil)
        #expect(cleanedSnapshot.stylePresetName == nil)
        #expect(app.gallery.loadImageData(for: cleanedRecord) == Data([1, 2, 3]))

        // 即使图库在冷启动后尚未懒加载（hasLoaded == false），直接删除配方也会落盘清理 SwiftData 归属
        let coldContainer = AppDependencies.makeModelContainer(inMemory: true)
        let recipeCold = StylePreset(name: "冷启动配方", positivePrompt: "oil painting")
        let coldSeedGallery = TestModelFactory.makeGalleryModel(modelContainer: coldContainer)
        coldSeedGallery.ingestGeneratedImages(
            [GeneratedImage(data: Data([9, 9]), seed: 77, format: .png)],
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl, oil painting"),
            stylePresetID: recipeCold.id,
            stylePresetName: recipeCold.name,
            stylePresetPrompt: recipeCold.positivePrompt
        )
        let coldApp = TestModelFactory.makeAppModel(
            dependencies: .preview(modelContainer: coldContainer)
        )
        #expect(!coldApp.gallery.hasLoaded)
        coldApp.generate.saveStylePreset(recipeCold, activate: false)
        coldApp.generate.deleteStylePreset(id: recipeCold.id)

        // 随后首次打开图库加载：作品仍在，但已删除配方的归属标签已彻底剥离
        coldApp.gallery.load()
        #expect(coldApp.gallery.records.count == 1)
        let coldRecord = try #require(coldApp.gallery.records.first)
        #expect(coldRecord.stylePresetID == nil)
        #expect(coldRecord.stylePresetName == nil)
        #expect(coldApp.gallery.decodedSnapshot(for: coldRecord).stylePresetID == nil)
        #expect(coldApp.gallery.decodedSnapshot(for: coldRecord).stylePresetName == nil)
    }
}
