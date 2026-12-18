import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct RecipeAndGalleryUndoTests {
    @Test("配方归档字段向后兼容解码，归档后自动取消激活、隐藏于常规列表并可在已归档筛选找回")
    func recipeArchiveLifecycleAndFiltering() throws {
        // 旧版 JSON 不含 isArchived 时默认解码为 false
        let legacyJSON = """
            {
                "id": "\(UUID().uuidString)",
                "name": "旧配方",
                "positivePrompt": "painterly"
            }
            """
        let decoded = try JSONDecoder().decode(StylePreset.self, from: Data(legacyJSON.utf8))
        #expect(!decoded.isArchived)

        let activePreset = StylePreset(
            name: "厚涂光影",
            positivePrompt: "painterly, soft light",
            vibeAttachments: [StylePresetVibeAttachment(imageFileName: "vibe-a.jpg")],
            isFavorite: true
        )
        let normalPreset = StylePreset(
            name: "清透赛璐璐",
            positivePrompt: "cel shading"
        )
        let model = TestModelFactory.makeGenerateModel(
            stylePresetStore: .inMemory([activePreset, normalPreset])
        )
        model.selectStylePreset(activePreset.id)
        #expect(model.activeStylePresetID == activePreset.id)

        // 归档正在激活的配方：自动取消激活，并从全部/收藏/含参考图筛选中隐藏
        model.toggleArchiveStylePreset(id: activePreset.id)
        #expect(model.activeStylePresetID == nil)
        #expect(model.hasArchivedStylePresets)
        #expect(model.filteredStylePresets(filter: .all).map(\.id) == [normalPreset.id])
        #expect(model.filteredStylePresets(filter: .favorites).isEmpty)
        #expect(model.filteredStylePresets(filter: .withVibe).isEmpty)
        #expect(model.filteredStylePresets(filter: .archived).map(\.id) == [activePreset.id])

        // 编辑已归档配方并保存时必须保留归档状态且不意外激活
        var draft = StylePresetDraft.fromExisting(try #require(model.stylePresets.first { $0.id == activePreset.id }))
        draft.name = "厚涂光影（归档改名）"
        let saved = try #require(model.saveStylePresetPreservingFavorite(draft: draft, activate: true))
        #expect(saved.isArchived)
        #expect(saved.isFavorite)
        #expect(model.activeStylePresetID == nil)

        // 取消归档后回到常规筛选
        model.toggleArchiveStylePreset(id: activePreset.id)
        #expect(!model.hasArchivedStylePresets)
        #expect(model.filteredStylePresets(filter: .all).map(\.id) == [activePreset.id, normalPreset.id])
        #expect(model.filteredStylePresets(filter: .archived).isEmpty)
    }

    @Test("配方删除支持无损撤销（原位顺序、激活态与磁盘图片完好恢复），提交后才清理孤立文件")
    func recipeUndoDeleteRestoresOrderActiveStateAndFiles() throws {
        let recipeFiles = InMemoryImageFileStore()
        try recipeFiles.saveImageData(Data([1, 2, 3]), fileName: "cover-a.jpg")
        try recipeFiles.saveImageData(Data([4, 5, 6]), fileName: "cover-b.jpg")
        try recipeFiles.saveImageData(Data([7, 8, 9]), fileName: "cover-c.jpg")

        let first = StylePreset(name: "一", positivePrompt: "a", coverImageFileName: "cover-a.jpg")
        let second = StylePreset(name: "二", positivePrompt: "b", coverImageFileName: "cover-b.jpg")
        let third = StylePreset(name: "三", positivePrompt: "c", coverImageFileName: "cover-c.jpg")
        let store = StylePresetStore.inMemory([first, second, third])
        let model = TestModelFactory.makeGenerateModel(
            recipeImageFiles: recipeFiles,
            stylePresetStore: store
        )
        model.selectStylePreset(second.id)

        // 删除中间配方（禁用自动定时器以便确定性验证）
        model.deleteStylePresetsWithUndo(ids: [second.id], autoCommitDelay: nil)
        #expect(model.stylePresets.map(\.id) == [first.id, third.id])
        #expect(model.activeStylePresetID == nil)
        #expect(model.pendingRecipeDeletion != nil)
        // 撤销窗口期内磁盘文件必须完好保留，即使此时修改其他配方也不能误清
        model.toggleFavoriteStylePreset(id: first.id)
        #expect((try? recipeFiles.loadImageData(fileName: "cover-b.jpg")) == Data([4, 5, 6]))

        // 点击撤销：精确回到原第 1 位，恢复激活态，且持久化已同步
        #expect(model.undoPendingRecipeDeletion())
        #expect(model.pendingRecipeDeletion == nil)
        #expect(model.stylePresets.map(\.id) == [first.id, second.id, third.id])
        #expect(model.activeStylePresetID == second.id)
        #expect(store.loadAll().map(\.id) == [first.id, second.id, third.id])

        // 再次删除并显式提交：此时才真正删除孤立封面文件
        model.deleteStylePresetsWithUndo(ids: [second.id, third.id], autoCommitDelay: nil)
        #expect(model.stylePresets.map(\.id) == [first.id])
        #expect((try? recipeFiles.loadImageData(fileName: "cover-b.jpg")) != nil)
        model.commitPendingRecipeDeletion()
        #expect(model.pendingRecipeDeletion == nil)
        #expect((try? recipeFiles.loadImageData(fileName: "cover-a.jpg")) != nil)
        #expect((try? recipeFiles.loadImageData(fileName: "cover-b.jpg")) == nil)
        #expect((try? recipeFiles.loadImageData(fileName: "cover-c.jpg")) == nil)
    }

    @Test("图库单删与批删支持无损撤销（重建 SwiftData 记录、收藏、自定义标签与原图字节），提交或二次删除释放空间")
    func galleryUndoDeleteRestoresRecordTagsAndImageData() throws {
        let imageFiles = InMemoryImageFileStore()
        let model = TestModelFactory.makeGalleryModel(imageFiles: imageFiles)
        let params = ImageGenerationParams(model: .v5Full, prompt: "moonlit cathedral", steps: 23)

        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([0xAA, 0xBB]), format: .png),
                GeneratedImage(data: Data([0xCC, 0xDD, 0xEE]), format: .png),
                GeneratedImage(data: Data([0x11, 0x22, 0x33, 0x44]), format: .png),
            ],
            params: params
        )
        #expect(model.records.count == 3)

        let target = model.records[1]
        let targetID = target.id
        let targetFileName = target.fileName
        model.toggleFavorite(id: targetID)
        model.addCustomTag("夜景", to: target)
        #expect(model.customTagCounts["夜景"] == 1)

        // 可撤销删除中间作品：内存与 SwiftData 立即移除，但磁盘原图保留
        model.deleteRecordsWithUndo(ids: [targetID], autoCommitDelay: nil)
        #expect(model.records.count == 2)
        #expect(model.record(for: targetID) == nil)
        #expect(model.customTagCounts["夜景"] == nil)
        #expect(model.pendingDeletion != nil)
        #expect((try? imageFiles.loadImageData(fileName: targetFileName)) == Data([0xCC, 0xDD, 0xEE]))

        // 执行撤销：无损还原 ID、收藏态、自定义标签、参数快照与原图可读性
        let restoredID = try #require(model.undoPendingDeletion())
        #expect(restoredID == targetID)
        #expect(model.pendingDeletion == nil)
        #expect(model.records.count == 3)
        let restored = try #require(model.record(for: targetID))
        #expect(restored.isFavorite)
        #expect(restored.customTags == ["夜景"])
        #expect(model.customTagCounts["夜景"] == 1)
        #expect(model.decodedSnapshot(for: restored).steps == 23)
        #expect(model.loadImageData(for: restored) == Data([0xCC, 0xDD, 0xEE]))

        // 连续发起第二笔可撤销删除时，自动提交第一笔并真正删除第一笔的原图文件
        let firstRecord = model.records[0]
        let thirdRecord = model.records[2]
        model.deleteRecordsWithUndo(ids: [firstRecord.id], autoCommitDelay: nil)
        #expect((try? imageFiles.loadImageData(fileName: firstRecord.fileName)) != nil)

        model.deleteRecordsWithUndo(ids: [thirdRecord.id], autoCommitDelay: nil)
        #expect((try? imageFiles.loadImageData(fileName: firstRecord.fileName)) == nil)
        #expect((try? imageFiles.loadImageData(fileName: thirdRecord.fileName)) != nil)

        model.commitPendingDeletion()
        #expect((try? imageFiles.loadImageData(fileName: thirdRecord.fileName)) == nil)
        #expect(model.records.count == 1)
    }

    @Test("生成画布移除成图后可通过 restoreCompletedImage 原位恢复")
    func generateStageRestoresRemovedCompletedImage() {
        let model = TestModelFactory.makeGenerateModel()
        let imgA = GeneratedImage(data: Data([1, 2]), index: 0, format: .png)
        let imgB = GeneratedImage(data: Data([3, 4]), index: 1, format: .png)
        model.restoreCompletedImage(imgA, at: 0)
        model.restoreCompletedImage(imgB, at: 1)
        #expect(model.phase.availableImages.count == 2)

        model.removeCompletedImage(at: 0)
        #expect(model.phase.availableImages.count == 1)
        #expect(model.phase.availableImages[0].data == Data([3, 4]))

        model.restoreCompletedImage(imgA, at: 0)
        #expect(model.phase.availableImages.count == 2)
        #expect(model.phase.availableImages[0].data == Data([1, 2]))
        #expect(model.phase.selectedPageIndex == 0)
    }
}
