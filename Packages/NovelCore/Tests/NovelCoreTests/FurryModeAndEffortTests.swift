import Foundation
import Testing

@testable import NovelCore

struct FurryModeAndEffortTests {
    @Test("Furry 模式在 V5 请求的基础提示词最前拼接 fur dataset，且位于质量标签之前")
    func prependsFurDatasetForV5() {
        let params = ImageGenerationParams(model: .v5Full, furryMode: true, prompt: "wolf boy", qualityToggle: true)
        let request = ImageGenerationRequest(params: params, defaultSeed: 1)
        #expect(request.input.hasPrefix("fur dataset, wolf boy"))
        #expect(request.input.hasSuffix("very aesthetic, masterpiece, no text"))
        let base = request.parameters.v4Prompt?.caption.baseCaption
        #expect(base?.hasPrefix("fur dataset, wolf boy") == true)
    }

    @Test("Anime 模式不带前缀；空提示词时前缀不带多余空格")
    func animeModeAndEmptyPrompt() {
        let anime = ImageGenerationRequest(
            params: ImageGenerationParams(model: .v5Full, prompt: "1girl", qualityToggle: false),
            defaultSeed: 1
        )
        #expect(anime.input == "1girl")

        let empty = ImageGenerationRequest(
            params: ImageGenerationParams(model: .v45Full, furryMode: true, prompt: "", qualityToggle: false),
            defaultSeed: 1
        )
        #expect(empty.input == "fur dataset,")
    }

    @Test("强度只在 V5 Full 家族可用，并在 Full 与 Medium 之间互转")
    func effortMapping() {
        #expect(NovelImageModel.v5Full.supportsEffort)
        #expect(NovelImageModel.v5FullMedium.supportsEffort)
        #expect(!NovelImageModel.v5Curated.supportsEffort)
        #expect(!NovelImageModel.v45Full.supportsEffort)

        #expect(NovelImageModel.v5Full.withEffort(medium: true) == .v5FullMedium)
        #expect(NovelImageModel.v5FullMedium.withEffort(medium: false) == .v5Full)
        #expect(NovelImageModel.v5FullInpainting.withEffort(medium: true) == .v5FullMediumInpainting)
        #expect(NovelImageModel.v45Full.withEffort(medium: true) == .v45Full)
        #expect(NovelImageModel.v5FullMedium.pickerRepresentative == .v5Full)
        #expect(NovelImageModel.v45Curated.pickerRepresentative == .v45Curated)
    }

    @Test("当前支持的 V4.5 与 V5 系列模型均支持 Furry 模式与 V4+ 结构化提示词")
    func furryModeSupport() {
        for model in NovelImageModel.selectableModels {
            #expect(model.supportsFurryMode)
            #expect(model.usesV4PromptStructure)
        }
    }

    @Test("V5 Medium 同步清空基础负向词与多角色负向词，并保留多角色正向词")
    func v5MediumClearsMultiCharacterNegativePrompts() {
        let params = ImageGenerationParams(
            model: .v5FullMedium,
            prompt: "2girls, sunset rooftop",
            negativePrompt: "extra fingers",
            ucPreset: .none,
            steps: 28,
            sampler: .dpmpp2M,
            noiseSchedule: .exponential,
            characterPrompts: [
                CharacterPrompt(
                    prompt: "girl, silver hair",
                    negativePrompt: "angry, blurry",
                    center: PromptCoordinates(x: 0.3, y: 0.5)
                ),
                CharacterPrompt(
                    prompt: "girl, black hair",
                    negativePrompt: "hat",
                    center: PromptCoordinates(x: 0.7, y: 0.5)
                ),
            ]
        )

        let request = ImageGenerationRequest(params: params, defaultSeed: 42)
        #expect(request.parameters.steps == 14)
        #expect(request.parameters.sampler == ImageSampler.eulerAncestral.rawValue)
        #expect(request.parameters.noiseSchedule == NoiseSchedule.karras.rawValue)
        #expect(request.parameters.negativePrompt == UndesiredContentPreset.heavy.promptPrefix(for: .v5FullMedium))
        #expect(
            request.parameters.v4Prompt?.caption.charCaptions.map(\.charCaption) == [
                "girl, silver hair",
                "girl, black hair",
            ])
        #expect(request.parameters.v4NegativePrompt?.caption.charCaptions.map(\.charCaption) == ["", ""])
    }
}
