import Foundation
import Testing

@testable import NovelCore

struct EnhanceAndGeometryTests {
    @Test("V5 Max Enhance 精确计算预期输出尺寸与 32 像素对齐计费尺寸，且校验输入像素上限")
    func resolvesMaxEnhanceGeometryAndLimits() throws {
        // 标准竖图 832x1216（~1.01MP）放大受限于 3,145,728 像素上限（约 1.76x）
        let portrait = try #require(MaxEnhanceGeometry.resolve(inputWidth: 832, inputHeight: 1_216))
        #expect(portrait.inputSize == .init(width: 832, height: 1_216))
        #expect(portrait.outputSize.pixels <= MaxEnhanceGeometry.maxOutputPixels)
        #expect(portrait.outputSize.width > 832 && portrait.outputSize.height > 1_216)
        #expect(portrait.pricingSize.width % 32 == 0 && portrait.pricingSize.height % 32 == 0)
        #expect(portrait.pricingSize.pixels <= MaxEnhanceGeometry.maxOutputPixels)
        #expect(portrait.pricingSize.pixels > AnlasCalculator.opusFreeMaxArea)

        // 小图 512x768 放大 2x 精确为 1024x1536
        let small = try #require(MaxEnhanceGeometry.resolve(inputWidth: 512, inputHeight: 768))
        #expect(small.outputSize == .init(width: 1_024, height: 1_536))
        #expect(small.pricingSize == .init(width: 1_024, height: 1_536))

        // 输入像素 >= 0.8 * 3,145,728（如 1600x1600 = 2,560,000）或 V4.5 或 infill 均禁止 Max Enhance
        #expect(
            MaxEnhanceGeometry.canApplyMaxEnhance(
                model: .v5Full,
                inputWidth: 832,
                inputHeight: 1_216,
                isInfill: false
            )
        )
        #expect(
            !MaxEnhanceGeometry.canApplyMaxEnhance(
                model: .v5Full,
                inputWidth: 1_600,
                inputHeight: 1_600,
                isInfill: false
            )
        )
        #expect(
            !MaxEnhanceGeometry.canApplyMaxEnhance(
                model: .v45Full,
                inputWidth: 832,
                inputHeight: 1_216,
                isInfill: false
            )
        )
        #expect(
            !MaxEnhanceGeometry.canApplyMaxEnhance(
                model: .v5Full,
                inputWidth: 832,
                inputHeight: 1_216,
                isInfill: true
            )
        )
    }

    @Test("V5 Max Enhance 拒绝与 infill 混用，且 AnlasCalculator 按 32 像素对齐目标尺寸计费")
    func rejectsMaxEnhanceOnInfillAndQuotesByPricingGeometry() {
        // 带蒙版的 infill 请求不得输出 upscaled_enhance / upscale
        let infillReq = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl",
                resolution: .normalPortrait,
                img2img: Img2ImgParameters(
                    sourceImageData: Data([0x01]),
                    maskData: Data([0x02]),
                    strength: 0.5,
                    upscaledEnhance: true,
                    upscaleBlurSigma: 0.35
                )
            ),
            defaultSeed: 9
        )
        #expect(infillReq.action == .infill)
        #expect(infillReq.parameters.upscaledEnhance == nil)
        #expect(infillReq.parameters.upscale == nil)

        // Opus 下 832x1216 普通 img2img 免费，但开启 Max Enhance 后计费尺寸 > 1MP 必须收费
        let plainImg2Img = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1,
            img2img: Img2ImgParameters(sourceImageData: Data([0x01]), strength: 0.5, upscaledEnhance: false)
        )
        let maxEnhance = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1,
            img2img: Img2ImgParameters(sourceImageData: Data([0x01]), strength: 0.5, upscaledEnhance: true)
        )
        #expect(AnlasCalculator.estimateCost(for: plainImg2Img, isOpus: true) == 0)
        #expect(AnlasCalculator.estimateCost(for: maxEnhance, isOpus: true) > 0)
        #expect(AnlasCalculator.estimateSequentialCost(for: maxEnhance, isOpus: true) > 0)
    }

    @Test("EnhanceMagnitude 1-5 映射与 1.5x 64 网格分辨率计算")
    func mapsEnhanceMagnitudeAndScaled15x() {
        #expect(EnhanceMagnitude.level1.strength == 0.20 && EnhanceMagnitude.level1.noise == 0.0)
        #expect(EnhanceMagnitude.level3.strength == 0.50 && EnhanceMagnitude.level3.noise == 0.0)
        #expect(EnhanceMagnitude.level5.strength == 0.70 && EnhanceMagnitude.level5.noise == 0.10)

        let scaled = MaxEnhanceGeometry.scaled15xResolution(inputWidth: 832, inputHeight: 1_216)
        #expect(scaled.width % 64 == 0 && scaled.height % 64 == 0)
        #expect(scaled.pixels <= MaxEnhanceGeometry.maxOutputPixels)
        #expect(scaled.width > 832 && scaled.height > 1_216)
    }
}
