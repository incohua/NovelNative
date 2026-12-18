import Foundation
import NovelCore
import Testing
import UIKit

@testable import NovelNative

@Suite("AI 提示词差异摘要、画师词排序与参考图画风复刻策略")
@MainActor
struct PromptDiffAndStyleReplicationTests {
    @Test("PromptDiffSummary 精准识别 AI 改写新增、移除与权重变化，且不误拆含空格数字标签")
    func diffSummaryComputesAdditionsAndRemovals() {
        let previous = "1girl, 1.2::A 3::, silver hair, blurry"
        let updated = "artist:wlop, 1girl, 1.5::A 3::, silver hair, volumetric lighting"

        let diff = PromptDiffSummary.compute(from: previous, to: updated)
        #expect(diff.hasChanges)
        #expect(diff.addedTags == ["artist:wlop", "1.5::A 3::", "volumetric lighting"])
        #expect(diff.removedTags == ["1.2::A 3::", "blurry"])

        let unchanged = PromptDiffSummary.compute(from: updated, to: updated)
        #expect(!unchanged.hasChanges)
    }

    @Test("画师/画风词默认置于描述词前，质量词置后，负向合并保持追加顺序")
    func artistAndStylePrecedesDescriptionPromptOrder() {
        let formatted = PromptTagHelper.formatPrompt(
            "masterpiece, 1girl, silver hair, twilight sky, artist:ciloranko, watercolor"
        )
        #expect(formatted == "artist:ciloranko, watercolor, 1girl, silver hair, twilight sky, masterpiece")

        let mergedPositive = PromptTagHelper.mergePrompts(
            "1girl, silver hair, masterpiece",
            with: "artist:ciloranko, watercolor, masterpiece"
        )
        #expect(mergedPositive == "artist:ciloranko, watercolor, 1girl, silver hair, masterpiece")

        let mergedNegative = PromptTagHelper.mergePrompts(
            "blurry",
            with: "lowres, bad anatomy",
            placingAdditionFirst: false
        )
        #expect(mergedNegative == "blurry, lowres, bad anatomy")
    }

    @Test("画师标签提取与剥离准确识别 artist: 与 by 前缀及权重包裹")
    func artistTagExtractionAndStripping() {
        let raw = "1.2::artist:wlop::, {by ciloranko}, 1girl, watercolor, silver hair, masterpiece"
        #expect(PromptTagHelper.isArtistTag("1.2::artist:wlop::"))
        #expect(PromptTagHelper.isArtistTag("{by ciloranko}"))
        #expect(!PromptTagHelper.isArtistTag("watercolor"))
        #expect(!PromptTagHelper.isArtistTag("1girl"))

        let extracted = PromptTagHelper.extractArtistTags(from: raw)
        #expect(extracted == ["1.2::artist:wlop::", "{by ciloranko}"])

        let stripped = PromptTagHelper.strippingArtistTags(from: raw)
        #expect(stripped == "1girl, watercolor, silver hair, masterpiece")
    }

    @Test("参考图复刻同款画风默认不混入画师词，显式开启开关才前置附带画师词")
    func referenceStyleReplicationOptInArtistTags() {
        let png = makeTinyPNG()
        let sourcePrompt = "artist:wlop, by ask, 1girl, silver hair, rain"

        // V4.5：默认走 Vibe 风格参考，不混入画师词
        let modelV45 = TestModelFactory.makeGenerateModel()
        modelV45.selectedModel = .v45Full
        modelV45.positivePrompt = "1girl, sunlit garden"
        modelV45.replicateStyleFromReferenceImage(
            png,
            mode: nil,
            sourcePrompt: sourcePrompt,
            includeArtistTags: false
        )
        #expect(modelV45.referenceDraft.mode == .vibe)
        #expect(modelV45.referenceDraft.vibeItems.count == 1)
        #expect(modelV45.positivePrompt == "1girl, sunlit garden")

        // 开启开关后前置并入原图画师词
        modelV45.replicateStyleFromReferenceImage(
            png,
            mode: .vibe,
            sourcePrompt: sourcePrompt,
            includeArtistTags: true
        )
        #expect(modelV45.positivePrompt == "artist:wlop, by ask, 1girl, sunlit garden")

        // V5：自动走精准画风参考（.style），默认同样不混入画师词
        let modelV5 = TestModelFactory.makeGenerateModel()
        modelV5.selectedModel = .v5Full
        modelV5.positivePrompt = "1boy, cyberpunk"
        modelV5.replicateStyleFromReferenceImage(
            png,
            mode: nil,
            sourcePrompt: sourcePrompt,
            includeArtistTags: false
        )
        #expect(modelV5.referenceDraft.mode == .character)
        #expect(modelV5.referenceDraft.preciseItems.first?.category == .style)
        #expect(modelV5.positivePrompt == "1boy, cyberpunk")
    }

    @Test("导入自带风格参考图的原图与转存配方时，默认不自动混入显式画师词且支持显式保留")
    func importedMetadataAndDraftSeparateReferenceFromArtistTagsByDefault() {
        let metadata = NovelImageMetadata(
            source: .pngTextChunk,
            model: .v45Full,
            prompt: "artist:wlop, painterly, 1girl, silver hair, masterpiece",
            vibeReferences: [
                VibeReference(encodedData: Data([0x11, 0x22]), strength: 0.65, informationExtracted: 0.85)
            ]
        )

        // 转存配方：默认不勾选 artist:wlop，开启显式选项才勾选
        let defaultDraft = StylePresetDraft.fromImportedMetadata(metadata, coverImageData: nil)
        #expect(!defaultDraft.selectedSourceTags.contains("artist:wlop"))
        #expect(defaultDraft.selectedSourceTags.contains("painterly"))
        #expect(defaultDraft.sourceTags.contains("artist:wlop"))

        let optInDraft = StylePresetDraft.fromImportedMetadata(
            metadata,
            coverImageData: nil,
            includeArtistTagsWhenHasVibe: true
        )
        #expect(optInDraft.selectedSourceTags.contains("artist:wlop"))

        // 导入套用：显式传 includeArtistTags = false 剥离画师词、保留其余描述与参考图
        let model = TestModelFactory.makeGenerateModel()
        model.applyImportedMetadata(metadata, includeArtistTags: false)
        #expect(!model.positivePrompt.contains("artist:wlop"))
        #expect(model.positivePrompt.contains("1girl"))
        #expect(model.referenceDraft.vibeItems.count == 1)

        // 显式传 includeArtistTags = true 保留画师词
        model.applyImportedMetadata(metadata, includeArtistTags: true)
        #expect(model.positivePrompt.contains("artist:wlop"))
    }

    private func makeTinyPNG() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format)
        return renderer.pngData { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
    }
}
