import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct GalleryDeleteBehaviorTests {
    @Test("单删更新图库结构版本、清理原图并在大图模式下顺滑衔接下一张或关闭")
    func singleDeleteUpdatesRecordsStructureAndViewerTarget() throws {
        let imageFiles = InMemoryImageFileStore()
        let model = TestModelFactory.makeGalleryModel(imageFiles: imageFiles)
        let params = ImageGenerationParams(model: .v45Full, prompt: "sunset coast")

        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([0x01, 0x02]), format: .png),
                GeneratedImage(data: Data([0x03, 0x04, 0x05]), format: .png),
                GeneratedImage(data: Data([0x06, 0x07, 0x08, 0x09]), format: .png),
            ],
            params: params
        )
        #expect(model.filteredRecords.count == 3)

        let first = model.filteredRecords[0]
        let middle = model.filteredRecords[1]
        let last = model.filteredRecords[2]

        model.openViewer(for: middle)
        let versionBeforeMiddleDelete = model.gridStructureVersion
        model.deleteRecords(ids: [middle.id])

        #expect(model.records.count == 2)
        #expect(model.filteredItems.map(\.id) == [first.id, last.id])
        #expect(model.gridStructureVersion > versionBeforeMiddleDelete)
        #expect(model.loadImageData(for: middle) == nil)
        #expect(model.isViewerPresented)
        #expect(model.viewerRecordID == last.id)

        // 删除末尾作品时，大图焦点回退至前一张
        model.deleteRecords(ids: [last.id])
        #expect(model.filteredItems.map(\.id) == [first.id])
        #expect(model.isViewerPresented)
        #expect(model.viewerRecordID == first.id)

        // 删除最后一张作品时，图库清空且关闭大图浏览态
        model.deleteRecords(ids: [first.id])
        #expect(model.records.isEmpty)
        #expect(model.filteredItems.isEmpty)
        #expect(!model.isViewerPresented)
        #expect(model.viewerRecordID == nil)
        #expect(try imageFiles.totalAllocatedBytes() == 0)
    }

    @Test("批量删除部分作品保持选择态，删空全部作品自动退出选择态")
    func batchDeleteSubsetAndEmptyAllExitsSelectionMode() throws {
        let imageFiles = InMemoryImageFileStore()
        let model = TestModelFactory.makeGalleryModel(imageFiles: imageFiles)
        let params = ImageGenerationParams(model: .v45Full, prompt: "starry night")

        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([1, 2]), format: .png),
                GeneratedImage(data: Data([3, 4]), format: .png),
                GeneratedImage(data: Data([5, 6]), format: .png),
            ],
            params: params
        )
        #expect(model.filteredItems.count == 3)

        model.enterSelectionMode()
        let firstTwoIDs = Set(model.filteredItems.prefix(2).map(\.id))
        model.selectedIDs = firstTwoIDs

        GalleryView.performBatchDelete(on: model)
        #expect(model.records.count == 1)
        #expect(model.filteredItems.count == 1)
        #expect(model.selectedIDs.isEmpty)
        #expect(model.isSelecting)

        let remainingID = try #require(model.filteredItems.first?.id)
        model.selectedIDs = [remainingID]
        GalleryView.performBatchDelete(on: model)

        #expect(model.records.isEmpty)
        #expect(model.filteredItems.isEmpty)
        #expect(model.selectedIDs.isEmpty)
        #expect(!model.isSelecting)
        #expect(try imageFiles.totalAllocatedBytes() == 0)
    }

    @Test("筛选视图下批量删空可见列表时自动退出选择态且保留其他记录")
    func batchDeleteEmptyingFilteredListExitsSelectionModeWhileKeepingOtherRecords() {
        let model = TestModelFactory.makeGalleryModel()
        let params = ImageGenerationParams(model: .v45Full, prompt: "forest cabin")

        model.ingestGeneratedImages(
            [
                GeneratedImage(data: Data([1]), format: .png),
                GeneratedImage(data: Data([2]), format: .png),
                GeneratedImage(data: Data([3]), format: .png),
            ],
            params: params
        )
        #expect(model.records.count == 3)

        let keptRecord = model.records[2]
        model.toggleFavorite(id: model.records[0].id)
        model.toggleFavorite(id: model.records[1].id)
        model.selectedFilter = .favorites
        #expect(model.filteredItems.count == 2)

        model.enterSelectionMode()
        model.toggleSelectAll(in: model.filteredItems)
        #expect(model.selectedIDs.count == 2)

        GalleryView.performBatchDelete(on: model)

        #expect(model.filteredItems.isEmpty)
        #expect(model.records.count == 1)
        #expect(model.records.first?.id == keptRecord.id)
        #expect(model.selectedIDs.isEmpty)
        #expect(!model.isSelecting)
    }

    @Test("大图分页纯删除差量计算返回精确的升序被删下标")
    func viewerDeletionDiffDetectsPureDeletions() {
        let idA = UUID()
        let idB = UUID()
        let idC = UUID()
        let idD = UUID()

        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB, idC], to: [idB, idC]) == [0])
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB, idC], to: [idA, idC]) == [1])
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB, idC], to: [idA, idB]) == [2])
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB, idC, idD], to: [idB, idD]) == [0, 2])
    }

    @Test("大图分页差量计算对删空、新增、重排或替换返回 nil 以回退全量刷新")
    func viewerDeletionDiffRejectsNonPureDeletionChanges() {
        let idA = UUID()
        let idB = UUID()
        let idC = UUID()
        let idX = UUID()

        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA], to: []) == nil)
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB], to: [idA, idB]) == nil)
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB], to: [idA, idB, idC]) == nil)
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB, idC], to: [idC, idA]) == nil)
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB, idC], to: [idA, idX]) == nil)
        #expect(GalleryViewerDeletionDiff.deletedIndices(from: [idA, idB], to: [idB, idA]) == nil)
    }
}
