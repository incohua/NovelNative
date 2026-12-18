import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct RecipeManagementTests {
    @Test("旧版不含 isFavorite 字段的配方 JSON 向后兼容解码为 false，新版收藏状态往返保留")
    func stylePresetIsFavoriteBackwardCompatibleCodable() throws {
        let legacyID = UUID()
        let legacyJSON = """
            {
                "id": "\(legacyID.uuidString)",
                "name": "旧版画风",
                "positivePrompt": "artist:wlop, painterly",
                "negativePrompt": "lowres"
            }
            """
        let decodedLegacy = try JSONDecoder().decode(StylePreset.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.id == legacyID)
        #expect(decodedLegacy.name == "旧版画风")
        #expect(decodedLegacy.isFavorite == false)

        let favorited = StylePreset(
            name: "收藏画风",
            positivePrompt: "cinematic lighting",
            isFavorite: true
        )
        let encoded = try JSONEncoder().encode(favorited)
        let roundTripped = try JSONDecoder().decode(StylePreset.self, from: encoded)
        #expect(roundTripped.isFavorite == true)
        #expect(roundTripped.name == "收藏画风")
    }

    @Test("筛选条件与排序方式正确计算可见配方，且支持收藏优先排序")
    func filteringAndSortingStylePresets() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let oldest = StylePreset(
            name: "Beta 水彩",
            positivePrompt: "watercolor",
            createdAt: baseDate,
            isFavorite: false
        )
        let middleFavVibe = StylePreset(
            name: "Alpha 夜景",
            positivePrompt: "cyberpunk, neon",
            createdAt: baseDate.addingTimeInterval(60),
            vibeAttachments: [
                StylePresetVibeAttachment(imageFileName: "vibe-neon.jpg", displayName: "霓虹参考")
            ],
            isFavorite: true
        )
        let newestVibe = StylePreset(
            name: "Gamma 胶片",
            positivePrompt: "film grain",
            createdAt: baseDate.addingTimeInterval(120),
            vibeAttachments: [
                StylePresetVibeAttachment(imageFileName: "vibe-film.jpg", displayName: "胶片颗粒")
            ],
            isFavorite: false
        )

        let model = TestModelFactory.makeGenerateModel(
            stylePresetStore: .inMemory([middleFavVibe, newestVibe, oldest])
        )

        #expect(
            model.filteredStylePresets(filter: .all, sortOrder: .custom).map(\.id) == [
                middleFavVibe.id, newestVibe.id, oldest.id,
            ])
        #expect(
            model.filteredStylePresets(filter: .all, sortOrder: .newestFirst).map(\.id) == [
                newestVibe.id, middleFavVibe.id, oldest.id,
            ])
        #expect(
            model.filteredStylePresets(filter: .all, sortOrder: .oldestFirst).map(\.id) == [
                oldest.id, middleFavVibe.id, newestVibe.id,
            ])
        #expect(
            RecipeSortOrder.allCases.map(\.symbolName) == [
                AppSymbols.sortCustom,
                AppSymbols.sortNewestFirst,
                AppSymbols.sortOldestFirst,
            ])

        #expect(
            model.filteredStylePresets(filter: .favorites, sortOrder: .newestFirst).map(\.id) == [
                middleFavVibe.id
            ])
        #expect(
            model.filteredStylePresets(filter: .withVibe, sortOrder: .newestFirst).map(\.id) == [
                newestVibe.id, middleFavVibe.id,
            ])

        #expect(
            model.filteredStylePresets(
                filter: .all,
                sortOrder: .custom,
                prioritizeFavorites: true
            ).map(\.id) == [middleFavVibe.id, newestVibe.id, oldest.id]
        )
    }

    @Test("搜索支持名称、正负向提示词、Vibe 附件名以及离线词库中文反查英文标签")
    func searchingStylePresetsWithTextVibeAndChineseCatalog() async {
        let catalog = InMemoryTagCatalogRepository(entries: [
            .init(name: "silver_hair", postCount: 120_000, zhCN: "银发"),
            .init(name: "cherry_blossoms", postCount: 95_000, zhCN: "樱花"),
        ])
        let silverPreset = StylePreset(
            name: "冷色厚涂",
            positivePrompt: "1.1::silver hair::, painterly",
            negativePrompt: "lowres, muddy colors"
        )
        let blossomPreset = StylePreset(
            name: "春日胶片",
            positivePrompt: "cherry blossoms, warm sunlight",
            negativePrompt: "monochrome",
            vibeAttachments: [
                StylePresetVibeAttachment(imageFileName: "spring-ref.jpg", displayName: "落樱光影")
            ]
        )

        let model = TestModelFactory.makeGenerateModel(
            stylePresetStore: .inMemory([silverPreset, blossomPreset]),
            tagCatalog: catalog
        )

        #expect(model.filteredStylePresets(searchText: "春日").map(\.id) == [blossomPreset.id])
        #expect(model.filteredStylePresets(searchText: "PAINTERLY").map(\.id) == [silverPreset.id])
        #expect(model.filteredStylePresets(searchText: "muddy").map(\.id) == [silverPreset.id])
        #expect(model.filteredStylePresets(searchText: "落樱").map(\.id) == [blossomPreset.id])
        #expect(model.filteredStylePresets(searchText: "spring-ref").map(\.id) == [blossomPreset.id])

        let englishTags = await model.searchRecipeCatalogEnglishTags(for: "银发")
        #expect(englishTags.contains("silver_hair"))
        #expect(
            model.filteredStylePresets(
                searchText: "银发",
                matchedCatalogEnglishTags: englishTags
            ).map(\.id) == [silverPreset.id]
        )
    }

    @Test("单个与批量收藏切换、编辑草稿保留收藏态均正确工作且不干扰激活配方")
    func favoriteTogglingAndDraftPreservation() {
        let first = StylePreset(name: "配方一", positivePrompt: "painterly", isFavorite: false)
        let second = StylePreset(name: "配方二", positivePrompt: "watercolor", isFavorite: true)
        let model = TestModelFactory.makeGenerateModel(
            stylePresetStore: .inMemory([first, second])
        )
        model.selectStylePreset(first.id)

        model.toggleFavoriteStylePreset(id: first.id)
        #expect(model.stylePresets.first { $0.id == first.id }?.isFavorite == true)
        #expect(model.activeStylePresetID == first.id)

        #expect(model.areAllStylePresetsFavorited(ids: [first.id, second.id]) == true)
        model.toggleFavoriteStylePresets(ids: [first.id, second.id])
        #expect(model.stylePresets.allSatisfy { !$0.isFavorite })

        model.toggleFavoriteStylePresets(ids: [first.id, second.id])
        #expect(model.stylePresets.allSatisfy { $0.isFavorite })

        var draft = StylePresetDraft.fromExisting(first)
        draft.name = "配方一（已改名）"
        let saved = model.saveStylePresetPreservingFavorite(draft: draft, activate: false)
        #expect(saved?.name == "配方一（已改名）")
        #expect(saved?.isFavorite == true)
        #expect(model.stylePresets.first { $0.id == first.id }?.isFavorite == true)
    }

    @Test("创建单个与批量副本生成防重名后缀、独立附件 ID，且与批量删除共享文件引用计数")
    func duplicateAndBatchDeleteStylePresets() throws {
        let recipeFiles = InMemoryImageFileStore()
        try recipeFiles.saveImageData(Data([1, 2, 3]), fileName: "shared-cover.jpg")
        try recipeFiles.saveImageData(Data([4, 5, 6]), fileName: "shared-vibe.jpg")
        try recipeFiles.saveImageData(Data([7, 8, 9]), fileName: "orphan-cover.jpg")

        let sourceVibe = StylePresetVibeAttachment(
            imageFileName: "shared-vibe.jpg",
            strength: 0.7,
            informationExtracted: 0.9,
            displayName: "氛围参考"
        )
        let source = StylePreset(
            name: "赛博夜景",
            positivePrompt: "neon lights",
            negativePrompt: "blurry",
            coverImageFileName: "shared-cover.jpg",
            vibeAttachments: [sourceVibe],
            isFavorite: true
        )
        let standalone = StylePreset(
            name: "孤立配方",
            positivePrompt: "sketch",
            coverImageFileName: "orphan-cover.jpg"
        )

        let model = TestModelFactory.makeGenerateModel(
            recipeImageFiles: recipeFiles,
            stylePresetStore: .inMemory([source, standalone])
        )
        model.selectStylePreset(source.id)

        let copySuffix = String(localized: "副本")
        let firstCopy = try #require(model.duplicateStylePreset(id: source.id))
        #expect(firstCopy.id != source.id)
        #expect(firstCopy.name == "赛博夜景 \(copySuffix)")
        #expect(firstCopy.positivePrompt == source.positivePrompt)
        #expect(firstCopy.negativePrompt == source.negativePrompt)
        #expect(firstCopy.coverImageFileName == "shared-cover.jpg")
        #expect(firstCopy.isFavorite == false)
        #expect(firstCopy.vibeAttachments.count == 1)
        #expect(firstCopy.vibeAttachments.first?.id != sourceVibe.id)
        #expect(firstCopy.vibeAttachments.first?.imageFileName == "shared-vibe.jpg")
        #expect(model.activeStylePresetID == source.id)

        let secondCopy = try #require(model.duplicateStylePreset(id: source.id))
        #expect(secondCopy.name == "赛博夜景 \(copySuffix) 2")

        let batchCopies = model.duplicateStylePresets(ids: [source.id, standalone.id])
        #expect(batchCopies.count == 2)
        #expect(batchCopies.map(\.name).contains("赛博夜景 \(copySuffix) 3"))
        #expect(batchCopies.map(\.name).contains("孤立配方 \(copySuffix)"))

        // 删除源配方与孤立配方及其副本：shared-cover/shared-vibe 仍被 firstCopy/secondCopy 引用而保留，orphan-cover 应被清理
        let standaloneCopyID = try #require(batchCopies.first { $0.name == "孤立配方 \(copySuffix)" }?.id)
        model.deleteStylePresets(ids: [source.id, standalone.id, standaloneCopyID])

        #expect(model.activeStylePresetID == nil)
        #expect(!model.stylePresets.contains { $0.id == source.id })
        #expect(!model.stylePresets.contains { $0.id == standalone.id })
        #expect((try? recipeFiles.loadImageData(fileName: "shared-cover.jpg")) != nil)
        #expect((try? recipeFiles.loadImageData(fileName: "shared-vibe.jpg")) != nil)
        #expect((try? recipeFiles.loadImageData(fileName: "orphan-cover.jpg")) == nil)
    }

    @Test("整理模式拖拽调序持久化保留至 StylePresetStore，且支持同名配方并发批量导出 PNG 分享卡")
    func dragReorderPersistenceAndBatchExportShareItems() async throws {
        let suiteName = "com.incohua.novelnative.tests.recipeReorder.\(UUID().uuidString)"
        let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            isolatedDefaults.removePersistentDomain(forName: suiteName)
        }

        let store = StylePresetStore(userDefaults: isolatedDefaults)
        let first = StylePreset(name: "同名画风", positivePrompt: "watercolor, soft light")
        let second = StylePreset(name: "赛博霓虹", positivePrompt: "cyberpunk, neon")
        let third = StylePreset(name: "同名画风", positivePrompt: "oil painting, impasto")
        store.saveAll([first, second, third])

        let model = TestModelFactory.makeGenerateModel(stylePresetStore: store)
        #expect(model.filteredStylePresets(sortOrder: .custom).map(\.id) == [first.id, second.id, third.id])

        // 将末尾第 3 项拖到顶部第 0 位 -> [third, first, second]
        model.moveStylePresets(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(model.filteredStylePresets(sortOrder: .custom).map(\.id) == [third.id, first.id, second.id])

        // 模拟应用冷启动重新加载同一 StylePresetStore，验证自定义顺序完整持久化
        let reloadedModel = TestModelFactory.makeGenerateModel(stylePresetStore: store)
        #expect(
            reloadedModel.filteredStylePresets(sortOrder: .custom).map(\.id) == [
                third.id, first.id, second.id,
            ]
        )

        // 批量选择两条同名配方，验证按可见顺序生成导出项且落盘路径互不覆盖
        let visible = reloadedModel.filteredStylePresets(sortOrder: .custom)
        let shareItems = reloadedModel.shareItemsForStylePresets(
            ids: [first.id, third.id],
            orderedBy: visible
        )
        #expect(shareItems.map(\.preset.id) == [third.id, first.id])

        let urlA = try await RecipeCardShareItem.writeTemporaryExportFile(for: shareItems[0])
        let urlB = try await RecipeCardShareItem.writeTemporaryExportFile(for: shareItems[1])
        defer {
            try? FileManager.default.removeItem(at: urlA.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: urlB.deletingLastPathComponent())
        }

        #expect(urlA != urlB)
        #expect(urlA.lastPathComponent == "同名画风.png")
        #expect(urlB.lastPathComponent == "同名画风.png")

        let extractedA = try RecipePNGCardCodec.extract(fromPNG: Data(contentsOf: urlA))
        let extractedB = try RecipePNGCardCodec.extract(fromPNG: Data(contentsOf: urlB))
        #expect(extractedA.positivePrompt == "oil painting, impasto")
        #expect(extractedB.positivePrompt == "watercolor, soft light")
    }

    @Test("含归档配方拖拽调序仅重排可见槽位、归档禁止套用且副本完整保留预编码签名")
    func archivedRecipeReorderExclusionAndDuplicateSignatures() throws {
        let store = StylePresetStore.inMemory()
        let activeA = StylePreset(name: "A", positivePrompt: "a")
        let archivedMid = StylePreset(name: "已归档", positivePrompt: "old", isArchived: true)
        let activeB = StylePreset(
            name: "B",
            positivePrompt: "b",
            vibeAttachments: [
                StylePresetVibeAttachment(
                    imageFileName: "vibe.jpg",
                    strength: 0.7,
                    informationExtracted: 0.8,
                    preencodedFileName: "vibe.naiv4vibe",
                    preencodedModelKeys: ["v4-5full"],
                    preencodedSignatures: ["v4-5full@0.80"]
                )
            ]
        )
        let activeC = StylePreset(name: "C", positivePrompt: "c")
        store.saveAll([activeA, archivedMid, activeB, activeC])

        let model = TestModelFactory.makeGenerateModel(stylePresetStore: store)
        let visible = model.filteredStylePresets(filter: .all, sortOrder: .custom)
        #expect(visible.map(\.id) == [activeA.id, activeB.id, activeC.id])

        // 在不含归档项的可见列表中将末尾 C（索引 2）拖到第 0 位：归档项必须原地保留在索引 1
        model.moveStylePresets(
            currentVisibleOrder: visible.map(\.id),
            fromOffsets: IndexSet(integer: 2),
            toOffset: 0
        )
        #expect(model.stylePresets.map(\.id) == [activeC.id, archivedMid.id, activeA.id, activeB.id])

        // 归档配方不得被 selectStylePreset 套用
        model.selectStylePreset(archivedMid.id)
        #expect(model.activeStylePresetID == nil)

        // 创建副本必须完整保留 preencodedSignatures，确保 Anlas 估算不失真
        let duplicated = try #require(model.duplicateStylePreset(id: activeB.id))
        #expect(duplicated.vibeAttachments.first?.preencodedSignatures == ["v4-5full@0.80"])
    }

    @Test("RecipeLibraryModel 独立操作与 GenerateModel 组合委托一致，归档与撤销删除自动清理并恢复选中配方")
    func recipeLibraryModelDelegationAndSelectionConsistency() throws {
        let presetA = StylePreset(name: "水彩 A", positivePrompt: "watercolor, soft light")
        let presetB = StylePreset(name: "油画 B", positivePrompt: "oil painting, impasto")
        let store = StylePresetStore.inMemory([presetA, presetB])
        let model = TestModelFactory.makeGenerateModel(stylePresetStore: store)

        // 1. 直接通过 recipes 子域执行收藏、复制、新建、重命名，GenerateModel 实时同步可见
        model.recipes.toggleFavoriteStylePreset(id: presetA.id)
        #expect(model.stylePresets.first(where: { $0.id == presetA.id })?.isFavorite == true)

        let duplicated = try #require(model.recipes.duplicateStylePreset(id: presetB.id))
        #expect(model.stylePresets.contains(where: { $0.id == duplicated.id }))

        var renamedEvents: [(UUID, String)] = []
        model.onStylePresetRenamed = { id, name in
            renamedEvents.append((id, name))
        }
        var updatedA = try #require(model.recipes.stylePresets.first(where: { $0.id == presetA.id }))
        updatedA.name = "透明水彩 A"
        model.recipes.saveStylePreset(updatedA)
        #expect(model.stylePresets.first(where: { $0.id == presetA.id })?.name == "透明水彩 A")
        #expect(renamedEvents.count == 1)
        #expect(renamedEvents.first?.0 == presetA.id)
        #expect(renamedEvents.first?.1 == "透明水彩 A")

        // 2. 双配方选中态下归档 A，自动清理 activeStylePresetID 并保留 comparisonStylePresetID
        model.setStyleComparison(presetA: presetA.id, presetB: presetB.id)
        #expect(model.activeStylePresetID == presetA.id)
        #expect(model.comparisonStylePresetID == presetB.id)

        model.recipes.setArchiveStylePreset(id: presetA.id, isArchived: true)
        #expect(model.activeStylePresetID == nil)
        #expect(model.comparisonStylePresetID == presetB.id)

        // 取消归档并重新双选后，通过 recipes 发起可撤销删除，自动清理选中态；撤销删除后自动恢复原选中态
        model.recipes.setArchiveStylePreset(id: presetA.id, isArchived: false)
        model.setStyleComparison(presetA: presetA.id, presetB: presetB.id)
        model.recipes.deleteStylePresetsWithUndo(ids: [presetA.id])
        #expect(model.activeStylePresetID == nil)
        #expect(model.pendingRecipeDeletion != nil)
        #expect(!model.stylePresets.contains(where: { $0.id == presetA.id }))

        model.recipes.undoPendingRecipeDeletion()
        #expect(model.pendingRecipeDeletion == nil)
        #expect(model.stylePresets.contains(where: { $0.id == presetA.id }))
        #expect(model.activeStylePresetID == presetA.id)
        #expect(model.comparisonStylePresetID == presetB.id)
    }
}
