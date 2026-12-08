import Foundation
import Testing

@testable import NovelCore

struct V5CreationCapabilitiesTests {
    // MARK: - 1. V5 22 角色与自由坐标

    @Test("V5 支持最多 22 位角色与自由坐标，V4.5 截断至 6 位")
    func enforcesDynamicCharacterCapsAndFreeformCoordinates() {
        #expect(NovelImageModel.v5Full.maxCharacterCount == 22)
        #expect(NovelImageModel.v5Curated.maxCharacterCount == 22)
        #expect(NovelImageModel.v5FullMedium.maxCharacterCount == 22)
        #expect(NovelImageModel.v45Full.maxCharacterCount == 6)
        #expect(NovelImageModel.v45Curated.maxCharacterCount == 6)
        #expect(NovelImageModel.v5Full.supportsFreeformCharacterCoordinates)
        #expect(!NovelImageModel.v45Full.supportsFreeformCharacterCoordinates)

        let characters: [CharacterPrompt] = (0..<25).map { index in
            CharacterPrompt(
                prompt: "character \(index + 1)",
                center: PromptCoordinates(
                    x: 0.04 + Double(index) * 0.035,
                    y: 0.10 + Double(index % 5) * 0.18
                ),
                isEnabled: true
            )
        }

        let v5Request = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "crowd scene",
                characterPrompts: characters,
                autoCharacterPositions: false
            ),
            defaultSeed: 1
        )
        let v5Chars = v5Request.parameters.v4Prompt?.caption.charCaptions ?? []
        #expect(v5Chars.count == 22)
        #expect(v5Chars[0].centers == [PromptCoordinates(x: 0.04, y: 0.10)])
        #expect(v5Chars[21].charCaption == "character 22")
        #expect(v5Request.parameters.v4Prompt?.useCoords == true)

        let v45Request = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v45Full,
                prompt: "crowd scene",
                characterPrompts: characters,
                autoCharacterPositions: false
            ),
            defaultSeed: 1
        )
        let v45Chars = v45Request.parameters.v4Prompt?.caption.charCaptions ?? []
        #expect(v45Chars.count == 6)
        #expect(v45Chars[5].charCaption == "character 6")
    }

    // MARK: - 2. V5 原生透明背景

    @Test("V5 透明背景开关自动追加标签与 tag_hint_transparent_background，防重复且不污染 V4.5")
    func transparentBackgroundTagAndWireHint() {
        let v5Params = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl, sticker",
            qualityTagPreset: .standard,
            transparentBackground: true
        )
        let v5Request = ImageGenerationRequest(params: v5Params, defaultSeed: 10)
        #expect(v5Request.parameters.tagHintTransparentBackground == true)
        #expect(v5Request.parameters.straightAlpha == true)
        #expect(v5Request.input == "1girl, sticker, transparent background, very aesthetic, masterpiece, no text")

        // 用户已手写 transparent background 时不重复追加
        let alreadyTagged = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl, 2.1::transparent background::, sticker",
            qualityTagPreset: .off,
            transparentBackground: true
        )
        let alreadyRequest = ImageGenerationRequest(params: alreadyTagged, defaultSeed: 10)
        #expect(alreadyRequest.input == "1girl, 2.1::transparent background::, sticker")
        #expect(alreadyRequest.parameters.tagHintTransparentBackground == true)

        // V4.5 不支持透明背景，不注入标签与 hint
        let v45Params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            qualityTagPreset: .off,
            transparentBackground: true
        )
        let v45Request = ImageGenerationRequest(params: v45Params, defaultSeed: 10)
        #expect(v45Request.input == "1girl")
        #expect(v45Request.parameters.tagHintTransparentBackground == nil)
    }

    // MARK: - 3. 数据集模式与元数据往返

    @Test("PromptDatasetMode 支持 background dataset 前缀拼接、防重复、旧版 Codable 兼容与元数据导入还原")
    func datasetModePrefixCodableAndMetadataRoundTrip() throws {
        let bgParams = ImageGenerationParams(
            model: .v5Full,
            datasetMode: .background,
            prompt: "alpine lake, morning mist",
            qualityTagPreset: .off
        )
        let bgRequest = ImageGenerationRequest(params: bgParams, defaultSeed: 5)
        #expect(bgRequest.input == "background dataset, alpine lake, morning mist")
        #expect(bgParams.prompt == "alpine lake, morning mist")
        #expect(bgParams.furryMode == false)

        // 用户已手动书写时不重复前缀
        let duplicateBG = ImageGenerationParams(
            model: .v5Full,
            datasetMode: .background,
            prompt: "background dataset, forest trail",
            qualityTagPreset: .off
        )
        #expect(duplicateBG.basePrompt(for: .v5Full) == "background dataset, forest trail")

        // 旧版 JSON 仅含 furryMode: true 时兼容解码为 .furry
        let legacyJSON = """
            {
              "model": "nai-diffusion-5-full",
              "furryMode": true,
              "prompt": "fox girl"
            }
            """
        let decodedLegacy = try JSONDecoder().decode(ImageGenerationParams.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.datasetMode == .furry)
        #expect(decodedLegacy.furryMode == true)
        #expect(decodedLegacy.transparentBackground == false)
        #expect(decodedLegacy.autoTextRendering == true)

        // PNG 文本块元数据导入还原 background datasetMode 与 transparentBackground
        let commentObject: [String: Any] = [
            "model": "nai-diffusion-5-full",
            "params_version": 4,
            "prompt": "background dataset, crystal vase, transparent background, very aesthetic, masterpiece, no text",
            "uc": "",
            "tag_hint_qt": 1,
            "tag_hint_uc_preset": 0,
            "tag_hint_transparent_background": true,
            "width": 832,
            "height": 1216,
            "steps": 28,
            "scale": 5.0,
            "seed": 42,
        ]
        let commentData = try JSONSerialization.data(withJSONObject: commentObject)
        let commentText = try #require(String(data: commentData, encoding: .utf8))
        let pngData = makeSyntheticPNGWithComment(commentText)

        let parsed = try NovelImageMetadataParser.parse(from: pngData)
        #expect(parsed.datasetMode == .background)
        #expect(parsed.furryMode == false)
        #expect(parsed.transparentBackground == true)
        #expect(parsed.prompt == "crystal vase")

        let roundTripped = parsed.toImageGenerationParams()
        #expect(roundTripped.datasetMode == .background)
        #expect(roundTripped.transparentBackground == true)
    }

    // MARK: - 4. V5 引号自动 Text: 渲染

    @Test("V5 引号自动 Text: 渲染：覆盖无引号、单/多段、中英日文本、手写 Text: 让位、开关关闭与 V4.5 跳过")
    func v5AutoTextRenderingPreprocessor() {
        // 无引号：保持原样
        let noQuotes = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl, cafe",
                qualityTagPreset: .off
            ),
            defaultSeed: 1
        )
        #expect(noQuotes.input == "1girl, cafe")

        // 英文弯双引号 + 中文/日文引号，跨主提示词与角色提示词按序收集并以空行分隔
        let multilingual = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "2girls, street sign saying “Hello World” and \"Café\"",
                qualityTagPreset: .light,
                characterPrompts: [
                    CharacterPrompt(prompt: "girl saying 「早上好」"),
                    CharacterPrompt(prompt: "boy whispering 『ありがとう』"),
                    CharacterPrompt(prompt: "disabled \"SKIP ME\"", isEnabled: false),
                ]
            ),
            defaultSeed: 1
        )
        #expect(
            multilingual.input
                == "2girls, street sign saying “Hello World” and \"Café\", very aesthetic, amazing quality, no text, Text: Hello World\n\nCafé\n\n早上好\n\nありがとう"
        )

        // 用户已手写显式 Text: 时自动让位，且质量词与透明背景插在 Text: 之前
        let explicit = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl, sign reading \"Ignored Auto\" Text: Manual Only",
                qualityTagPreset: .standard,
                transparentBackground: true,
                autoTextRendering: true
            ),
            defaultSeed: 1
        )
        #expect(
            explicit.input
                == "1girl, sign reading \"Ignored Auto\", transparent background, very aesthetic, masterpiece, no text, Text: Manual Only"
        )

        // 角色提示词包含手写 text:（小写）时也自动让位
        let charExplicit = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl, sign \"Hello\"",
                qualityTagPreset: .off,
                characterPrompts: [
                    CharacterPrompt(prompt: "speech bubble text: Keep Manual")
                ]
            ),
            defaultSeed: 1
        )
        #expect(charExplicit.input == "1girl, sign \"Hello\"")

        // 未闭合孤立引号（如英寸符号）忽略不误提取，也不吞噬后续合法引号
        let unclosed = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl, 5\" tall figurine",
                qualityTagPreset: .off
            ),
            defaultSeed: 1
        )
        #expect(unclosed.input == "1girl, 5\" tall figurine")

        let inchPlusQuote = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl, 5\" tall, sign \"OPEN\"",
                qualityTagPreset: .off
            ),
            defaultSeed: 1
        )
        #expect(inchPlusQuote.input == "1girl, 5\" tall, sign \"OPEN\", Text: OPEN")

        // 引号内部包含 Text: 时不从引号正中间撕裂提示词
        let quotedTextMarker = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl, sign reading \"Error: Text: 404\"",
                qualityTagPreset: .standard,
                transparentBackground: true,
                autoTextRendering: true
            ),
            defaultSeed: 1
        )
        #expect(
            quotedTextMarker.input
                == "1girl, sign reading \"Error: Text: 404\", transparent background, very aesthetic, masterpiece, no text, Text: Error: Text: 404"
        )

        // 关闭 autoTextRendering 开关时不自动追加
        let disabledSwitch = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl, sign \"OPEN\"",
                qualityTagPreset: .off,
                autoTextRendering: false
            ),
            defaultSeed: 1
        )
        #expect(disabledSwitch.input == "1girl, sign \"OPEN\"")

        // V4.5 不触发自动 Text: 提取
        let v45Quotes = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v45Full,
                prompt: "1girl, sign \"OPEN\"",
                qualityTagPreset: .off
            ),
            defaultSeed: 1
        )
        #expect(v45Quotes.input == "1girl, sign \"OPEN\"")
    }

    // MARK: - 5. 行内 | 多角色语法与词条解析器

    @Test("行内 | 语法准确切分基础词与角色段，保护 ||...|| 随机块与 /*...*/ 注释，且不与逗号解析冲突")
    func inlineCharacterSeparatorAndTagParser() {
        let parsed = InlineCharacterPromptParser.parse(
            "2girls, park, ||sunny|rainy|| | girl, silver hair | boy, ||red|blue|| jacket"
        )
        #expect(parsed?.basePrompt == "2girls, park, ||sunny|rainy||")
        #expect(parsed?.characterPrompts == ["girl, silver hair", "boy, ||red|blue|| jacket"])

        // 纯随机块不含角色分隔符，返回 nil
        #expect(InlineCharacterPromptParser.parse("1girl, ||red hair|blue hair||, rain") == nil)
        // 转义 \| 不触发拆分
        #expect(InlineCharacterPromptParser.parse("1girl, a \\| b") == nil)

        // PromptTagParser 识别单竖线为边界且保护随机块内部单竖线
        let tokens = PromptTagParser.parse("2girls, park | girl, silver hair")
        #expect(tokens.map(\.text) == ["2girls", "park", "girl", "silver hair"])

        let randomizerTokens = PromptTagParser.parse("1girl, ||red hair|blue hair||, rain")
        #expect(randomizerTokens.map(\.text) == ["1girl", "||red hair|blue hair||", "rain"])
    }

    // MARK: - 6. 上下文 Token 计量器与三档模型上限

    @Test("三档模型 Token 上限准确且估算器随提示词与增强开关单调增长")
    func promptTokenEstimatorAndModelLimits() {
        #expect(NovelImageModel.v45Full.estimatedMaxPromptTokens == 512)
        #expect(NovelImageModel.v45Curated.estimatedMaxPromptTokens == 512)
        #expect(NovelImageModel.v5Curated.estimatedMaxPromptTokens == 703)
        #expect(NovelImageModel.v5Full.estimatedMaxPromptTokens == 1_471)
        #expect(NovelImageModel.v5FullMedium.estimatedMaxPromptTokens == 1_471)

        #expect(PromptTokenEstimator.estimateTokens(for: "") == 0)
        let shortCount = PromptTokenEstimator.estimateTokens(for: "1girl, silver hair")
        let longCount = PromptTokenEstimator.estimateTokens(
            for: "1girl, silver hair, detailed fantasy castle at sunset, golden light, volumetric clouds, 魔法少女"
        )
        #expect(shortCount > 0)
        #expect(longCount > shortCount)

        let baseParams = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl, silver hair",
            qualityTagPreset: .off
        )
        let enhancedParams = ImageGenerationParams(
            model: .v5Full,
            datasetMode: .background,
            prompt: "1girl, silver hair",
            qualityTagPreset: .standard,
            transparentBackground: true
        )
        #expect(
            PromptTokenEstimator.estimateEffectivePositiveTokens(for: enhancedParams)
                > PromptTokenEstimator.estimateEffectivePositiveTokens(for: baseParams)
        )

        // V5 Full Medium 启用精准参考自动升档 V5 Full 时，负向词 Token 估算应包含用户自定义负面词
        let mediumPlain = ImageGenerationParams(
            model: .v5FullMedium,
            prompt: "1girl",
            negativePrompt: "extra fingers, bad anatomy, watermark, blurry, distorted limbs",
            ucPreset: .heavy
        )
        var mediumWithPrecise = mediumPlain
        mediumWithPrecise.directorReferences = [DirectorReference(imageData: Data([0x01]), kind: .character)]
        #expect(
            PromptTokenEstimator.estimateEffectiveNegativeTokens(for: mediumWithPrecise)
                > PromptTokenEstimator.estimateEffectiveNegativeTokens(for: mediumPlain)
        )
    }

    // MARK: - Helpers

    private func makeSyntheticPNGWithComment(_ comment: String) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // IHDR: 1x1 RGBA
        var ihdr = Data()
        ihdr.append(contentsOf: [0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0])
        appendPNGChunk(type: "IHDR", payload: ihdr, to: &data)

        var textPayload = Data("Comment".utf8)
        textPayload.append(0)
        textPayload.append(Data(comment.utf8))
        appendPNGChunk(type: "tEXt", payload: textPayload, to: &data)
        appendPNGChunk(type: "IEND", payload: Data(), to: &data)
        return data
    }

    private func appendPNGChunk(type: String, payload: Data, to data: inout Data) {
        var length = UInt32(payload.count).bigEndian
        data.append(Data(bytes: &length, count: 4))
        data.append(Data(type.utf8))
        data.append(payload)
        var zeroCRC: UInt32 = 0
        data.append(Data(bytes: &zeroCRC, count: 4))
    }
}
