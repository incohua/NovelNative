import CoreGraphics
import Foundation
import NovelCore
import Testing
import UIKit

@testable import NovelNative

@MainActor
struct StageAndLightboxTests {
    private func makeImage(tag: UInt8, seed: Int? = nil, format: ImageOutputFormat = .png) -> GeneratedImage {
        GeneratedImage(
            data: Data([0x89, 0x50, 0x4E, 0x47, tag, tag &+ 1, tag &+ 2, tag &+ 3]),
            index: Int(tag),
            seed: seed,
            format: format
        )
    }

    @Test("removeCompletedImage 删除多图中间项并同步修正 selectedIndex 与尺寸数组")
    func removeCompletedImageMiddle() {
        let model = TestModelFactory.makeGenerateModel()
        let img0 = makeImage(tag: 1, seed: 100)
        let img1 = makeImage(tag: 2, seed: 200)
        let img2 = makeImage(tag: 3, seed: 300)
        let params = ImageGenerationParams(model: .v45Full, prompt: "1girl", resolution: .normalPortrait)

        model.acceptProducedImages([img0, img1, img2], usedParams: params)
        model.selectCompletedImage(at: 1)
        model.isLightboxPresented = true

        model.removeCompletedImage(at: 1)

        #expect(model.phase.availableImages.map(\.data) == [img0.data, img2.data])
        #expect(model.phase.selectedPageIndex == 1)
        #expect(model.phase.selectedImage?.data == img2.data)
        #expect(model.completedImageDimensions.count == 2)
        #expect(model.isLightboxPresented)
    }

    @Test("removeCompletedImage 删除末尾项与前序项时正确保持或左移选中下标")
    func removeCompletedImageTrailingAndEarlier() {
        let model = TestModelFactory.makeGenerateModel()
        let img0 = makeImage(tag: 10, seed: 101)
        let img1 = makeImage(tag: 11, seed: 102)
        let img2 = makeImage(tag: 12, seed: 103)
        let params = ImageGenerationParams(model: .v45Full, prompt: "landscape", resolution: .normalLandscape)

        model.acceptProducedImages([img0, img1, img2], usedParams: params)
        model.selectCompletedImage(at: 2)

        // 删除末尾选中项 -> 回退到新的末尾（index 1）
        model.removeCompletedImage(at: 2)
        #expect(model.phase.availableImages.map(\.data) == [img0.data, img1.data])
        #expect(model.phase.selectedPageIndex == 1)
        #expect(model.phase.selectedImage?.data == img1.data)

        // 当前停留在 index 1，删除前面的 index 0 -> 选中下标左移到 0，继续指向同一张 img1
        model.removeCompletedImage(at: 0)
        #expect(model.phase.availableImages.map(\.data) == [img1.data])
        #expect(model.phase.selectedPageIndex == 0)
        #expect(model.phase.selectedImage?.data == img1.data)
        #expect(model.completedImageDimensions.count == 1)
    }

    @Test("removeCompletedImage 删空最后一张后关闭灯箱、回到 idle 并清理 previousCompletedPhase")
    func removeCompletedImageLastClosesLightboxAndResetsIdle() {
        let model = TestModelFactory.makeGenerateModel()
        let onlyImage = makeImage(tag: 21, seed: 999)
        let params = ImageGenerationParams(model: .v45Full, prompt: "solo", resolution: .normalSquare)

        model.acceptProducedImages([onlyImage], usedParams: params)
        model.isLightboxPresented = true

        model.removeCompletedImage(at: 0)

        #expect(model.phase == .idle)
        #expect(!model.isLightboxPresented)
        #expect(model.completedImageDimensions.isEmpty)
        #expect(!model.hasCompletedArtwork)

        // 验证 previousCompletedPhase 已被同步清理，错误回退不会让已删除图片复活
        model.restorePhaseAfterFailure()
        #expect(model.phase == .idle)
    }

    @Test("removeCompletedImage 对越界下标与 idle 状态安全无操作")
    func removeCompletedImageOutOfBoundsAndIdleSafe() {
        let model = TestModelFactory.makeGenerateModel()
        model.removeCompletedImage(at: 0)
        #expect(model.phase == .idle)

        let img = makeImage(tag: 30, seed: 303)
        model.acceptProducedImages([img], usedParams: ImageGenerationParams(model: .v45Full, prompt: "cat"))
        model.removeCompletedImage(at: -1)
        model.removeCompletedImage(at: 5)
        #expect(model.phase.availableImages.count == 1)
    }

    @Test("灯箱记录匹配在最近 24 条内按 seed 精确命中，并在同 seed 冲突时按原图字节消歧")
    func lightboxMatchesRecordBySeedAndExactBytes() {
        let gallery = TestModelFactory.makeGalleryModel()
        let imgA = makeImage(tag: 41, seed: 42_001, format: .png)
        let imgB = makeImage(tag: 42, seed: 42_002, format: .png)
        let imgBDuplicateSeed = makeImage(tag: 43, seed: 42_002, format: .png)

        let params = ImageGenerationParams(model: .v45Full, prompt: "1girl, night sky", outputFormat: .png)
        gallery.ingestGeneratedImages([imgA], params: params)
        gallery.ingestGeneratedImages([imgB], params: params)
        gallery.ingestGeneratedImages([imgBDuplicateSeed], params: params)

        let matchedA = GenerateImageLightboxView.matchGalleryRecord(for: imgA, in: gallery)
        #expect(matchedA != nil)
        #expect(gallery.loadImageData(for: matchedA!) == imgA.data)

        let matchedB = GenerateImageLightboxView.matchGalleryRecord(for: imgB, in: gallery)
        #expect(matchedB != nil)
        #expect(gallery.loadImageData(for: matchedB!) == imgB.data)

        let matchedDup = GenerateImageLightboxView.matchGalleryRecord(for: imgBDuplicateSeed, in: gallery)
        #expect(matchedDup != nil)
        #expect(gallery.loadImageData(for: matchedDup!) == imgBDuplicateSeed.data)
        #expect(matchedB?.id != matchedDup?.id)
    }

    @Test("灯箱记录匹配优先使用稳定 galleryRecordID，且同固定种子记录已删时绝不误删图库别图")
    func lightboxNeverMismatchesDifferentImageSharingFixedSeed() throws {
        let gallery = TestModelFactory.makeGalleryModel()
        let params = ImageGenerationParams(model: .v45Full, prompt: "1girl", seed: 77_777, outputFormat: .png)

        let idA = UUID()
        let idB = UUID()
        let imgA = GeneratedImage(
            data: Data([0x89, 0x50, 0x4E, 0x47, 0xA1]), index: 0, seed: 77_777, format: .png, galleryRecordID: idA)
        let imgB = GeneratedImage(
            data: Data([0x89, 0x50, 0x4E, 0x47, 0xB2]), index: 0, seed: 77_777, format: .png, galleryRecordID: idB)

        gallery.ingestGeneratedImages([imgA], params: params)
        gallery.ingestGeneratedImages([imgB], params: params)

        // 精确按 galleryRecordID 命中各自记录
        #expect(GenerateImageLightboxView.matchGalleryRecord(for: imgA, in: gallery)?.id == idA)
        #expect(GenerateImageLightboxView.matchGalleryRecord(for: imgB, in: gallery)?.id == idB)

        // 删除 imgA 对应的图库记录后，图库仅剩同固定种子的 imgB；此时 imgA 必须返回 nil 绝不误命中 imgB
        gallery.deleteRecords(ids: [idA])
        #expect(GenerateImageLightboxView.matchGalleryRecord(for: imgA, in: gallery) == nil)

        // 即使历史无 galleryRecordID 的成图，单条同 seed 候选字节不一致时也必须返回 nil
        let legacyUnmatched = GeneratedImage(
            data: Data([0x89, 0x50, 0x4E, 0x47, 0xCC]), index: 0, seed: 77_777, format: .png)
        #expect(GenerateImageLightboxView.matchGalleryRecord(for: legacyUnmatched, in: gallery) == nil)
    }

    @Test("灯箱记录匹配在无 seed 时按字节命中，并仅检索最近 24 条记录")
    func lightboxMatchesWithoutSeedAndRespectsPrefix24() {
        let gallery = TestModelFactory.makeGalleryModel()
        let params = ImageGenerationParams(model: .v45Full, prompt: "forest", outputFormat: .png)

        let oldestImage = makeImage(tag: 50, seed: nil, format: .png)
        gallery.ingestGeneratedImages([oldestImage], params: params)

        let matchedImmediately = GenerateImageLightboxView.matchGalleryRecord(for: oldestImage, in: gallery)
        #expect(matchedImmediately != nil)

        // 再插入 24 条更新记录，将 oldestImage 推到第 25 位（超出 prefix(24)）
        for offset in 0..<24 {
            let filler = makeImage(tag: UInt8(60 + offset), seed: 50_000 + offset, format: .png)
            gallery.ingestGeneratedImages([filler], params: params)
        }

        let matchedAfterEviction = GenerateImageLightboxView.matchGalleryRecord(for: oldestImage, in: gallery)
        #expect(matchedAfterEviction == nil)
    }

    @Test("灯箱未命中图库记录时构造稳定的内存兜底记录与快照")
    func lightboxFallbackRecordAndSnapshotIsStable() {
        let model = TestModelFactory.makeGenerateModel()
        model.positivePrompt = "1girl, silver hair"
        model.negativePrompt = "lowres"
        let image = makeImage(tag: 90, seed: 777_888, format: .webp)

        let first = GenerateImageLightboxView.makeFallbackRecordAndSnapshot(for: image, at: 0, model: model)
        let second = GenerateImageLightboxView.makeFallbackRecordAndSnapshot(for: image, at: 0, model: model)
        let item = GalleryItem(record: first.record)

        #expect(first.record.id == second.record.id)
        #expect(item.prompt == "1girl, silver hair")
        #expect(item.negativePrompt == "lowres")
        #expect(item.formatRawValue == "webp")
        #expect(first.snapshot.seed == 777_888)
        #expect(first.record.fileName.isEmpty)
    }

    @Test("大图 1x 上滑详情手势门控：放行纯净上滑，拦截双指放大态、下拉退场与横向翻页")
    func viewerSwipeUpGestureDirectionAndZoomGate() {
        // 1. 1x 未放大 + 明确向上轻扫 -> 允许启动并触发阈值
        #expect(
            ZoomableScrollContainerView.shouldBeginSwipeUp(
                isZoomed: false,
                velocity: CGPoint(x: 15, y: -320),
                translation: CGPoint(x: 4, y: -18)
            )
        )
        #expect(
            ZoomableScrollContainerView.hasReachedSwipeUpThreshold(
                translation: CGPoint(x: 6, y: -42),
                velocity: CGPoint(x: 10, y: -180)
            )
        )
        // 短促快速上拂也应顺滑命中
        #expect(
            ZoomableScrollContainerView.hasReachedSwipeUpThreshold(
                translation: CGPoint(x: 3, y: -20),
                velocity: CGPoint(x: 20, y: -520)
            )
        )

        // 2. 已放大态（> 1x）自由平移图像 -> 一律拦截，绝不误弹半屏详情
        #expect(
            !ZoomableScrollContainerView.shouldBeginSwipeUp(
                isZoomed: true,
                velocity: CGPoint(x: 0, y: -600),
                translation: CGPoint(x: 0, y: -50)
            )
        )

        // 3. 向下滑动（留给 iOS 26 .zoom 跟手退出）-> 一律拦截
        #expect(
            !ZoomableScrollContainerView.shouldBeginSwipeUp(
                isZoomed: false,
                velocity: CGPoint(x: 0, y: 260),
                translation: CGPoint(x: 0, y: 24)
            )
        )
        #expect(
            !ZoomableScrollContainerView.hasReachedSwipeUpThreshold(
                translation: CGPoint(x: 0, y: 48),
                velocity: CGPoint(x: 0, y: 400)
            )
        )

        // 4. 横向或斜向滑动（留给多图左右翻页）-> 一律拦截
        #expect(
            !ZoomableScrollContainerView.shouldBeginSwipeUp(
                isZoomed: false,
                velocity: CGPoint(x: -360, y: -120),
                translation: CGPoint(x: -24, y: -12)
            )
        )
        #expect(
            !ZoomableScrollContainerView.hasReachedSwipeUpThreshold(
                translation: CGPoint(x: -44, y: -38),
                velocity: CGPoint(x: -500, y: -500)
            )
        )

        // 5. 微小上移且速度不足 -> 不误触
        #expect(
            !ZoomableScrollContainerView.hasReachedSwipeUpThreshold(
                translation: CGPoint(x: 2, y: -18),
                velocity: CGPoint(x: 5, y: -180)
            )
        )
    }

    @Test("ZoomableScrollContainerView 在放大态容器尺寸变更后缩回 1x 时自动按新尺寸重算适配框")
    func zoomableScrollContainerRefitsWhenReturningToMinimumZoomAfterBoundsChange() {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200))
        let image = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        }

        let container = ZoomableScrollContainerView(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        container.setImage(image, resetZoom: true)
        container.layoutIfNeeded()
        #expect(abs(container.imageView.frame.width - 400) < 1)
        #expect(abs(container.imageView.frame.height - 200) < 1)

        // 放大至 2x 后模拟横竖屏/分屏/Inspector 展开导致容器变窄为 200pt
        container.zoomScale = 2.0
        container.frame = CGRect(x: 0, y: 0, width: 200, height: 800)
        container.layoutIfNeeded()

        // 缩回 1x 时必须按 200pt 宽度重算适配框为 200x100，不能停留在旧 400x200
        container.resetZoom(animated: false)
        #expect(abs(container.imageView.frame.width - 200) < 1)
        #expect(abs(container.imageView.frame.height - 100) < 1)
    }

    @Test("InpaintMaskState 增量缓存 hasPaintedRegion 在画笔、橡皮、撤销、重做与反选下均精确一致")
    func inpaintMaskStateIncrementalHasPaintedRegionMatchesPixelTruth() {
        var mask = InpaintMaskState()
        #expect(!mask.hasPaintedRegion)

        let brushStroke = MaskStroke(
            points: [CGPoint(x: 0.5, y: 0.5)],
            normalizedLineWidth: 0.12,
            isEraser: false
        )
        mask.appendStroke(brushStroke)
        #expect(mask.hasPaintedRegion)

        // 用更粗橡皮完整擦掉同一位置后 hasPaintedRegion 必须回到 false
        let eraseStroke = MaskStroke(
            points: [CGPoint(x: 0.5, y: 0.5)],
            normalizedLineWidth: 0.30,
            isEraser: true
        )
        mask.appendStroke(eraseStroke)
        #expect(!mask.hasPaintedRegion)

        // 撤销橡皮 -> 恢复 true；重做橡皮 -> 回到 false
        mask.undo()
        #expect(mask.hasPaintedRegion)
        mask.redo()
        #expect(!mask.hasPaintedRegion)

        // 反选蒙版 -> true；清空 -> false
        mask.toggleInverted()
        #expect(mask.hasPaintedRegion)
        mask.clear()
        #expect(!mask.hasPaintedRegion)
    }

    @Test("GeneratedImagePagingContainerView 基于稳定身份准确计算纯删除下标")
    func generatedImagePagingDeletionDiffUsesStableIdentity() {
        let img0 = makeImage(tag: 1, seed: 100)
        let img1 = makeImage(tag: 2, seed: 200)
        let img2 = makeImage(tag: 3, seed: 300)
        let oldIDs = [img0, img1, img2].map(GeneratedImageStableID.init)
        let afterDeleteFirst = [img1, img2].map(GeneratedImageStableID.init)
        #expect(GeneratedImagePagingContainerView.deletedIndices(from: oldIDs, to: afterDeleteFirst) == [0])

        let afterDeleteMiddle = [img0, img2].map(GeneratedImageStableID.init)
        #expect(GeneratedImagePagingContainerView.deletedIndices(from: oldIDs, to: afterDeleteMiddle) == [1])
    }

    @Test("单图灯箱删除并关闭后，通过 GenerateModel 撤销可同步恢复主画布成图与图库记录")
    func singleImageLightboxDeleteUndoRestoresStageAndGallery() {
        let gallery = TestModelFactory.makeGalleryModel()
        let model = TestModelFactory.makeGenerateModel()
        let recordID = UUID()
        let onlyImage = GeneratedImage(
            data: Data([0x89, 0x50, 0x4E, 0x47, 0x77, 0x88]),
            index: 0,
            seed: 4242,
            format: .png,
            galleryRecordID: recordID
        )
        let params = ImageGenerationParams(model: .v45Full, prompt: "solo artwork")
        gallery.ingestGeneratedImages([onlyImage], params: params)
        model.acceptProducedImages([onlyImage], usedParams: params)
        model.isLightboxPresented = true

        gallery.deleteRecordsWithUndo(ids: [recordID], autoCommitDelay: nil)
        model.recordStageImageDeletion(
            image: onlyImage,
            index: 0,
            hadGalleryRecord: true,
            autoClearDelay: nil
        )
        model.removeCompletedImage(at: 0)

        #expect(model.phase == .idle)
        #expect(!model.isLightboxPresented)
        #expect(gallery.record(for: recordID) == nil)
        #expect(model.pendingStageImageDeletion != nil)

        // 主画布点击撤销 -> 图库与主画布同步恢复
        let restored = model.undoPendingStageImageDeletion(gallery: gallery)
        #expect(restored)
        #expect(model.phase.selectedImage?.galleryRecordID == recordID)
        #expect(gallery.record(for: recordID) != nil)
        #expect(model.pendingStageImageDeletion == nil)
    }

    @Test("GalleryViewerDeletionDiff.insertedIndices 精确识别撤销恢复后的局部插入下标")
    func galleryViewerInsertionDiffIdentifiesUndoInsertedIndices() {
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let d = UUID()

        #expect(GalleryViewerDeletionDiff.insertedIndices(from: [a, c], to: [a, b, c]) == [1])
        #expect(GalleryViewerDeletionDiff.insertedIndices(from: [b], to: [a, b, c]) == [0, 2])
        #expect(GalleryViewerDeletionDiff.insertedIndices(from: [a, b], to: [a, b]) == nil)
        #expect(GalleryViewerDeletionDiff.insertedIndices(from: [a, b, c], to: [a, d, b]) == nil)
    }
}
