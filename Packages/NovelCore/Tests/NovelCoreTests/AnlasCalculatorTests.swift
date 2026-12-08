import Foundation
import Testing

@testable import NovelCore

struct AnlasCalculatorTests {
    @Test("Opus 会员在 1024×1024 且 28 步内单张免费，超出张数按单价计费")
    func opusDiscountAppliesWithinLimits() {
        let single = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1
        )
        #expect(AnlasCalculator.estimateCost(for: single, isOpus: true) == 0)
        #expect(AnlasCalculator.estimateCost(for: single, isOpus: false) > 0)

        let batch = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 3
        )
        let singleNonOpus = AnlasCalculator.estimateCost(for: single, isOpus: false)
        #expect(AnlasCalculator.estimateCost(for: batch, isOpus: true) == singleNonOpus * 2)
    }

    @Test("超过 28 步或大尺寸时不触发 Opus 免费额度")
    func opusDiscountSkippedOverThreshold() {
        let overSteps = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 32,
            sampleCount: 1
        )
        #expect(AnlasCalculator.estimateCost(for: overSteps, isOpus: true) > 0)

        let large = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .largePortrait,
            steps: 28,
            sampleCount: 1
        )
        #expect(AnlasCalculator.estimateCost(for: large, isOpus: true) > 0)
    }

    @Test("角色参考图额外叠加 Anlas 附加费")
    func addsDirectorReferenceSurcharge() {
        let ref = DirectorReference(imageData: Data([0x01]))
        let withRef = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 2,
            directorReferences: [ref]
        )
        let withoutRef = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 2
        )

        let diff =
            AnlasCalculator.estimateCost(for: withRef, isOpus: true)
            - AnlasCalculator.estimateCost(for: withoutRef, isOpus: true)
        #expect(diff == 10)
    }

    @Test("逐张串行估算在 Opus 免费阈值内多张全免，超出阈值按单张乘以张数计费")
    func sequentialCostAppliesOpusFreePerRequest() {
        let opusFreeBatch = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 4
        )
        #expect(AnlasCalculator.estimateSequentialCost(for: opusFreeBatch, isOpus: true) == 0)

        var single = opusFreeBatch
        single.sampleCount = 1
        let singleNonOpus = AnlasCalculator.estimateCost(for: single, isOpus: false)
        #expect(AnlasCalculator.estimateSequentialCost(for: opusFreeBatch, isOpus: false) == singleNonOpus * 4)

        let opusLargeBatch = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .largePortrait,
            steps: 28,
            sampleCount: 3
        )
        var singleLarge = opusLargeBatch
        singleLarge.sampleCount = 1
        #expect(
            AnlasCalculator.estimateSequentialCost(for: opusLargeBatch, isOpus: true)
                == AnlasCalculator.estimateCost(for: singleLarge, isOpus: true) * 3
        )
    }

    @Test("预编码 Vibe 编码费为 0，未缓存 Vibe 在非 V5 模型按 2 Anlas/张整批一次性计费")
    func vibeEncodingSurchargeAppliesOnlyToUncachedNonV5Vibes() {
        let v45Batch = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 4
        )
        #expect(AnlasCalculator.estimateSequentialCost(for: v45Batch, isOpus: true, uncachedVibeCount: 0) == 0)
        #expect(AnlasCalculator.estimateSequentialCost(for: v45Batch, isOpus: true, uncachedVibeCount: 2) == 4)
        #expect(
            AnlasCalculator.estimateCost(for: v45Batch, isOpus: false, uncachedVibeCount: 2)
                == AnlasCalculator.estimateCost(for: v45Batch, isOpus: false, uncachedVibeCount: 0) + 4)

        let v5Batch = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 2
        )
        #expect(AnlasCalculator.estimateSequentialCost(for: v5Batch, isOpus: true, uncachedVibeCount: 3) == 0)
    }

    @Test("精准参考生效时与 Vibe 互斥；图生图与 Vibe 共存时正常叠加编码费与超额加费")
    func vibeEncodingSurchargeWithDirectorAndImg2Img() {
        let withDirector = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1,
            directorReferences: [DirectorReference(imageData: Data([0x01]))]
        )
        #expect(
            AnlasCalculator.estimateCost(for: withDirector, isOpus: true, uncachedVibeCount: 3)
                == AnlasCalculator.estimateCost(for: withDirector, isOpus: true, uncachedVibeCount: 0)
        )
        #expect(
            AnlasCalculator.estimateSequentialCost(for: withDirector, isOpus: true, uncachedVibeCount: 3)
                == AnlasCalculator.estimateSequentialCost(for: withDirector, isOpus: true, uncachedVibeCount: 0)
        )

        // 官方协议允许 V4.5 图生图同时携带 Vibe，编码费（2×未缓存）与超额加费（>4 张每张 +2）均须计入
        let withImg2Img = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 2,
            img2img: Img2ImgParameters(sourceImageData: Data([0x02]), strength: 0.7)
        )
        let img2imgBaseline = AnlasCalculator.estimateCost(
            for: withImg2Img,
            isOpus: true,
            uncachedVibeCount: 0,
            activeVibeCount: 0
        )
        let img2imgWithSixVibesTwoUncached = AnlasCalculator.estimateCost(
            for: withImg2Img,
            isOpus: true,
            uncachedVibeCount: 2,
            activeVibeCount: 6
        )
        // 2 张未缓存编码费 = 4；超额 (6-4)=2 张 × 2 样本 × 2 = 8；合计 +12
        #expect(img2imgWithSixVibesTwoUncached == img2imgBaseline + 12)
        #expect(
            AnlasCalculator.estimateSequentialCost(
                for: withImg2Img,
                isOpus: true,
                uncachedVibeCount: 2,
                activeVibeCount: 6
            ) == 4 + 2 * 2 * 2
        )
    }

    @Test("v5Curated 局部重绘路由至 v45CuratedInpainting，V5 配额耗尽时仍享受 V4.5 Opus 免费额度")
    func v5CuratedInfillRoutesToV45InpaintingForBillingAndModelResolution() {
        let params = ImageGenerationParams(
            model: .v5Curated,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1,
            img2img: Img2ImgParameters(
                sourceImageData: Data([0x01]),
                maskData: Data([0x02]),
                strength: 0.75
            )
        )
        #expect(ImageGenerationRequest.resolveEffectiveModel(for: params) == .v45CuratedInpainting)
        #expect(AnlasCalculator.estimateCost(for: params, isOpus: true, isV5QuotaDepleted: true) == 0)
        #expect(AnlasCalculator.estimateSequentialCost(for: params, isOpus: true, isV5QuotaDepleted: true) == 0)
    }

    @Test("DirectorReference fidelity 钳制至 0...1 且 PreciseReferenceEntry.enabled 与 reference.isEnabled 单源同步")
    func directorReferenceFidelityClampAndEntryEnabledSync() {
        let clampedHigh = DirectorReference(imageData: Data([0x01]), fidelity: 2.5)
        let clampedLow = DirectorReference(imageData: Data([0x01]), fidelity: -0.4)
        #expect(clampedHigh.fidelity == 1.0)
        #expect(clampedLow.fidelity == 0.0)

        var entry = PreciseReferenceEntry(
            filename: "ref.png",
            enabled: false,
            reference: DirectorReference(imageData: Data([0x01]), isEnabled: true)
        )
        #expect(entry.enabled == false)
        #expect(entry.reference.isEnabled == false)
        entry.enabled = true
        #expect(entry.reference.isEnabled == true)
    }

    @Test("V5 免费配额耗尽时取消 V5 的 Opus 免费额度，不影响 V4.5")
    func v5QuotaDepletionDisablesV5OpusFreeOnly() {
        let v5 = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 2
        )
        #expect(AnlasCalculator.estimateSequentialCost(for: v5, isOpus: true, isV5QuotaDepleted: false) == 0)
        #expect(
            AnlasCalculator.estimateSequentialCost(for: v5, isOpus: true, isV5QuotaDepleted: true)
                == AnlasCalculator.estimateSequentialCost(for: v5, isOpus: false)
        )

        let v45 = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 2
        )
        #expect(AnlasCalculator.estimateSequentialCost(for: v45, isOpus: true, isV5QuotaDepleted: true) == 0)
    }

    @Test("Director Tools 与 Upscale 计费：bg-removal 在 Opus 下永不免费，其他工具 1024 内免费")
    func estimatesDirectorToolsAndUpscaleCost() {
        let bgOpus = AnlasCalculator.estimateDirectorToolCost(
            kind: .backgroundRemoval,
            width: 832,
            height: 1216,
            isOpus: true
        )
        let lineartOpus = AnlasCalculator.estimateDirectorToolCost(
            kind: .lineart,
            width: 832,
            height: 1216,
            isOpus: true
        )
        let lineartNonOpus = AnlasCalculator.estimateDirectorToolCost(
            kind: .lineart,
            width: 832,
            height: 1216,
            isOpus: false
        )
        #expect(lineartOpus == 0)
        #expect(lineartNonOpus > 0)
        #expect(bgOpus == 3 * lineartNonOpus + 5)

        #expect(AnlasCalculator.estimateUpscaleCost(width: 512, height: 512, isOpus: true) == 0)
        #expect(AnlasCalculator.estimateUpscaleCost(width: 832, height: 1216, isOpus: true) == 5)
        #expect(AnlasCalculator.estimateUpscaleCost(width: 1024, height: 1536, isOpus: true) == 7)
    }
}
