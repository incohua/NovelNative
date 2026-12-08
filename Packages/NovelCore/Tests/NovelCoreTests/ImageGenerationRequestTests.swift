import Foundation
import Testing

@testable import NovelCore

struct ImageGenerationRequestTests {
    @Test("V4.5 多角色坐标提示词与 Euler Ancestral 兼容字段正确序列化")
    func encodesV45MultiCharacterRequest() throws {
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, silver hair",
            negativePrompt: "blurry",
            qualityToggle: true,
            ucPreset: .heavy,
            resolution: .normalPortrait,
            steps: 28,
            scale: 5.5,
            cfgRescale: 0.15,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 123_456,
            sampleCount: 1,
            characterPrompts: [
                CharacterPrompt(
                    prompt: "blue dress",
                    negativePrompt: "hat",
                    center: .grid(column: 1, row: 2),
                    isEnabled: true
                ),
                CharacterPrompt(
                    prompt: "ignored character",
                    isEnabled: false
                ),
            ]
        )

        let wire = ImageGenerationRequest(params: params, stream: .sse)
        let encoded = try JSONEncoder().encode(wire)
        let jsonObject = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        let root = try #require(jsonObject)

        #expect(root["model"] as? String == "nai-diffusion-4-5-full")
        #expect(root["action"] as? String == "generate")
        #expect((root["input"] as? String)?.contains("very aesthetic, masterpiece, no text") == true)

        let p = try #require(root["parameters"] as? [String: Any])
        #expect(p["params_version"] as? Int == 3)
        #expect(p["width"] as? Int == 832)
        #expect(p["height"] as? Int == 1216)
        #expect(p["stream"] as? String == "sse")
        #expect(p["deliberate_euler_ancestral_bug"] as? Bool == false)
        #expect(p["prefer_brownian"] as? Bool == true)
        #expect(p["sm"] == nil)

        let v4Prompt = try #require(p["v4_prompt"] as? [String: Any])
        #expect(v4Prompt["use_coords"] as? Bool == true)
        let caption = try #require(v4Prompt["caption"] as? [String: Any])
        let charCaptions = try #require(caption["char_captions"] as? [[String: Any]])
        #expect(charCaptions.count == 1)
        #expect(charCaptions[0]["char_caption"] as? String == "blue dress")
    }

    @Test("可选模型仅含 V4.5/V5 系列，旧版原始标识安全解码为 custom，请求始终使用 V4+ 结构化提示词")
    func v45PlusOnlyAndLegacyCustomDecode() throws {
        #expect(
            NovelImageModel.selectableModels == [
                .v45Full,
                .v45Curated,
                .v5Full,
                .v5FullMedium,
                .v5Curated,
            ]
        )

        let legacyIdentifiers = [
            "nai-diffusion-3",
            "nai-diffusion-3-inpainting",
            "nai-diffusion-furry-3",
            "nai-diffusion-furry-3-inpainting",
            "nai-diffusion-4-full",
            "nai-diffusion-4-full-inpainting",
            "nai-diffusion-4-curated-preview",
            "nai-diffusion-4-curated-inpainting",
        ]
        for raw in legacyIdentifiers {
            let data = try JSONEncoder().encode(raw)
            let decoded = try JSONDecoder().decode(NovelImageModel.self, from: data)
            #expect(decoded == .custom(raw))
            #expect(decoded.rawIdentifier == raw)
        }

        let params = ImageGenerationParams(
            model: .v45Curated,
            prompt: "landscape, sunset",
            smea: true,
            smeaDyn: true
        )
        let wire = ImageGenerationRequest(params: params, defaultSeed: 99)
        #expect(wire.parameters.sm == nil)
        #expect(wire.parameters.smDyn == nil)
        #expect(wire.parameters.v4Prompt != nil)
        #expect(wire.parameters.v4NegativePrompt != nil)
        #expect(wire.parameters.paramsVersion == 3)
    }

    @Test("V5 Medium 自动收敛步数/采样器，且禁止参考图")
    func enforcesV5MediumConstraints() {
        let ref = VibeReference(encodedData: Data([0x01, 0x02]), strength: 0.7)
        let params = ImageGenerationParams(
            model: .v5FullMedium,
            prompt: "cat",
            negativePrompt: "custom uc",
            steps: 32,
            cfgRescale: 0.4,
            sampler: .dpmpp2M,
            noiseSchedule: .exponential,
            vibeReferences: [ref]
        )

        let wire = ImageGenerationRequest(params: params, defaultSeed: 77)
        #expect(wire.parameters.paramsVersion == 4)
        #expect(wire.parameters.steps == 14)
        #expect(wire.parameters.sampler == "k_euler_ancestral")
        #expect(wire.parameters.noiseSchedule == "karras")
        #expect(wire.parameters.cfgRescale == nil)
        #expect(wire.parameters.referenceImageMultiple == nil)
        #expect(wire.parameters.straightAlpha == true)
    }

    @Test("局部重绘自动切换为 -inpainting 模型，且 Director Reference 与 Vibe 互斥")
    func mapsInpaintModelAndDirectorExclusivity() {
        let vibe = VibeReference(encodedData: Data([0x01]))
        let director = DirectorReference(
            imageData: Data([0x02]), kind: .characterAndStyle, strength: 0.9, fidelity: 0.8)
        let img = Img2ImgParameters(
            sourceImageData: Data([0x10]),
            maskData: Data([0x20]),
            strength: 0.65
        )
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "red ribbon",
            img2img: img,
            vibeReferences: [vibe],
            directorReferences: [director]
        )

        let wire = ImageGenerationRequest(params: params, defaultSeed: 12)
        #expect(wire.action == .infill)
        #expect(wire.model == "nai-diffusion-4-5-full-inpainting")
        #expect(wire.parameters.addOriginalImage == true)
        #expect(wire.parameters.img2img?.strength == 0.65)
        #expect(wire.parameters.directorReferenceImages?.count == 1)
        #expect(wire.parameters.directorReferenceDescriptions?.first?.caption.baseCaption == "character&style")
        #expect(wire.parameters.directorReferenceSecondaryStrengthValues == [0.2])
        #expect(wire.parameters.referenceImageMultiple == nil)
    }

    @Test("V4.5 精确参考保真度反向映射为 1 - fidelity，图生图透传顶层 color_correct")
    func mapsDirectorFidelityInverseAndImg2ImgColorCorrect() throws {
        let refs = [
            DirectorReference(imageData: Data([0x01]), kind: .character, strength: 1.0, fidelity: 1.0),
            DirectorReference(imageData: Data([0x02]), kind: .character, strength: 0.7, fidelity: 0.8),
            DirectorReference(imageData: Data([0x03]), kind: .characterAndStyle, strength: 0.5, fidelity: 0.0),
        ]
        let refWire = ImageGenerationRequest(
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl", directorReferences: refs),
            defaultSeed: 10
        )
        #expect(refWire.parameters.directorReferenceSecondaryStrengthValues == [0.0, 0.2, 1.0])

        let imgWire = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl",
                img2img: Img2ImgParameters(sourceImageData: Data([0xAA]), strength: 0.6, colorCorrect: false)
            ),
            defaultSeed: 11
        )
        #expect(imgWire.action == .img2img)
        #expect(imgWire.parameters.colorCorrect == false)
        #expect(imgWire.parameters.img2img == nil)

        let encoded = try JSONEncoder().encode(imgWire)
        let root = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let p = try #require(root["parameters"] as? [String: Any])
        #expect(p["color_correct"] as? Bool == false)
    }

    @Test("官方质量词三档、无 nsfw 前缀负面词、v5Curated 重绘路由与采样器白名单对齐")
    func alignsOfficialQualityTagsUCPresetsInpaintingAndSamplers() throws {
        #expect(
            UndesiredContentPreset.qualityTags(for: .v45Full, preset: .standard)
                == "location, very aesthetic, masterpiece, no text"
        )
        #expect(
            UndesiredContentPreset.qualityTags(for: .v45Full, preset: .light)
                == "location, very aesthetic, masterpiece, no text"
        )
        #expect(
            UndesiredContentPreset.qualityTags(for: .v5Full, preset: .standard)
                == "very aesthetic, masterpiece, no text"
        )
        #expect(
            UndesiredContentPreset.qualityTags(for: .v5Full, preset: .light)
                == "very aesthetic, amazing quality, no text"
        )
        #expect(UndesiredContentPreset.qualityTags(for: .v5Full, preset: .off) == nil)

        for model in [NovelImageModel.v45Full, .v5Full, .v5Curated] {
            for preset in UndesiredContentPreset.allCases {
                if let prefix = preset.promptPrefix(for: model) {
                    #expect(!prefix.hasPrefix("nsfw, "))
                }
            }
        }

        let v5LightReq = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl",
                qualityTagPreset: .light,
                ucPreset: .humanFocus
            ),
            defaultSeed: 12
        )
        #expect(v5LightReq.input == "1girl, very aesthetic, amazing quality, no text")
        #expect(v5LightReq.parameters.tagHintQT == 3)
        #expect(v5LightReq.parameters.tagHintUCPreset == 4)

        // v5Curated 不存在独立 -inpainting 后端，必须路由到 v45CuratedInpainting
        #expect(NovelImageModel.v5Curated.inpaintingVariant == .v45CuratedInpainting)
        let v5CuratedInpaint = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Curated,
                prompt: "flower",
                img2img: Img2ImgParameters(sourceImageData: Data([0x01]), maskData: Data([0x02]))
            ),
            defaultSeed: 13
        )
        #expect(v5CuratedInpaint.model == "nai-diffusion-4-5-curated-inpainting")

        // ddim_v3 从可选列表剔除，但历史存档仍可安全解码
        #expect(!ImageSampler.selectableSamplers.contains(.ddimV3))
        let decodedLegacy = try JSONDecoder().decode(ImageSampler.self, from: Data(#""ddim_v3""#.utf8))
        #expect(decodedLegacy == .ddimV3)
    }

    @Test("多角色开启自动站位时将 v4_prompt.use_coords 置为 false")
    func encodesAutoCharacterPositions() throws {
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "2girls",
            characterPrompts: [
                CharacterPrompt(prompt: "blue hair", center: .grid(column: 1, row: 2)),
                CharacterPrompt(prompt: "pink hair", center: .grid(column: 3, row: 2)),
            ],
            autoCharacterPositions: true
        )

        let wire = ImageGenerationRequest(params: params, defaultSeed: 88)
        let v4Prompt = try #require(wire.parameters.v4Prompt)
        #expect(v4Prompt.useCoords == false)
        #expect(v4Prompt.caption.charCaptions.count == 2)
    }

    @Test("负面词预设按模型精确映射，选无预设时不误发为重度预设 0")
    func mapsUndesiredContentPresetPerModelAccurately() {
        #expect(UndesiredContentPreset.none.promptPrefix(for: .v45Full) == nil)
        #expect(UndesiredContentPreset.none.wirePresetIndex(for: .v45Full) == 4)
        #expect(UndesiredContentPreset.none.wirePresetIndex(for: .v45Curated) == 3)
        #expect(UndesiredContentPreset.none.wirePresetIndex(for: .v5Full) == nil)

        let curatedHuman = UndesiredContentPreset.humanFocus.promptPrefix(for: .v45Curated)
        #expect(curatedHuman?.contains("bad anatomy") == true)
        #expect(UndesiredContentPreset.humanFocus.wirePresetIndex(for: .v45Curated) == 2)

        let noneRequest = ImageGenerationRequest(
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl", ucPreset: .none),
            defaultSeed: 7
        )
        #expect(noneRequest.parameters.ucPreset == 4)
    }

    @Test("ImageGenerationParams 种子解析、上限钳制与多图边界递增")
    func parsesClampsAndOffsetsSeedsSafely() {
        #expect(ImageGenerationParams.parseSeed("") == nil)
        #expect(ImageGenerationParams.parseSeed("  \n ") == nil)
        #expect(ImageGenerationParams.parseSeed("abc") == nil)

        #expect(ImageGenerationParams.parseSeed("0") == 0)
        #expect(ImageGenerationParams.parseSeed("000000000042") == 42)
        #expect(ImageGenerationParams.parseSeed(" 3,849,201,944\n") == 3_849_201_944)
        #expect(ImageGenerationParams.parseSeed("4294967287") == ImageGenerationParams.maxSeed)
        #expect(ImageGenerationParams.parseSeed("4294967288") == ImageGenerationParams.maxSeed)
        #expect(ImageGenerationParams.parseSeed("99999999999999999999") == ImageGenerationParams.maxSeed)

        #expect(ImageGenerationParams.offsetSeed(200, by: 0) == 200)
        #expect(ImageGenerationParams.offsetSeed(200, by: 2) == 202)
        #expect(ImageGenerationParams.offsetSeed(ImageGenerationParams.maxSeed, by: 0) == ImageGenerationParams.maxSeed)
        #expect(ImageGenerationParams.offsetSeed(ImageGenerationParams.maxSeed, by: 1) == 0)
        #expect(ImageGenerationParams.offsetSeed(ImageGenerationParams.maxSeed, by: 2) == 1)
        #expect(ImageGenerationParams.stepSeed(100, by: -1) == 99)
        #expect(ImageGenerationParams.stepSeed(0, by: -1) == ImageGenerationParams.maxSeed)
        #expect(ImageGenerationParams.stepSeed(ImageGenerationParams.maxSeed, by: 1) == 0)

        for _ in 0..<50 {
            let generated = ImageGenerationParams.randomSeed()
            #expect((1...ImageGenerationParams.maxSeed).contains(generated))
        }

        let clampedRequest = ImageGenerationRequest(
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl", seed: UInt32.max)
        )
        #expect(clampedRequest.parameters.seed == ImageGenerationParams.maxSeed)
    }

    @Test("生图请求自动剥离主提示词、负向词与多角色提示词中的 /*...*/ 禁用标签")
    func stripsDisabledTagsFromGenerationRequest() throws {
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, /*1.2::serafuku::*/, silver hair",
            negativePrompt: "/*lowres*/, blurry",
            qualityToggle: true,
            ucPreset: .none,
            characterPrompts: [
                CharacterPrompt(
                    prompt: "/*red ribbon*/, blue dress",
                    negativePrompt: "hat, /*glasses*/",
                    center: .grid(column: 2, row: 2),
                    isEnabled: true
                )
            ]
        )

        let wire = ImageGenerationRequest(params: params, defaultSeed: 42)
        #expect(wire.input.hasPrefix("1girl, silver hair, "))
        #expect(!wire.input.contains("serafuku"))
        #expect(!wire.input.contains("/*"))
        #expect(wire.parameters.negativePrompt == "blurry")
        #expect(wire.parameters.v4Prompt?.caption.baseCaption == wire.input)
        #expect(wire.parameters.v4Prompt?.caption.charCaptions.first?.charCaption == "blue dress")
        #expect(wire.parameters.v4NegativePrompt?.caption.baseCaption == "blurry")
        #expect(wire.parameters.v4NegativePrompt?.caption.charCaptions.first?.charCaption == "hat")

        // 全部标签均禁用时，质量词前不应残留多余逗号
        let allDisabled = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v45Full,
                prompt: "/*1girl*/, /*silver hair*/",
                qualityToggle: true,
                ucPreset: .none
            ),
            defaultSeed: 43
        )
        #expect(!allDisabled.input.hasPrefix(","))
        #expect(allDisabled.input == UndesiredContentPreset.qualityTags(for: .v45Full))
    }

    @Test("OpenAI 兼容生图请求同样剥离主提示词与负向词中的禁用标签")
    func openAIImagesServiceStripsDisabledTags() async throws {
        let captured = LockedBox<Data?>(nil)
        let http = RequestCapturingHTTPClient { request in
            captured.set(request.httpBody)
            let body = """
                {"data":[{"b64_json":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="}]}
                """
            return (Data(body.utf8), 200)
        }
        let server = ServerProfile(
            name: "OpenAI Compat",
            baseURL: try #require(URL(string: "https://example.com/v1")),
            kind: .custom,
            apiStyle: .openAIImages
        )
        let client = APIClient(server: server, token: "test-token", http: http)
        let service = OpenAIImagesService(client: client)

        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, /*serafuku*/, blue eyes",
            negativePrompt: "/*blurry*/, watermark",
            qualityToggle: false,
            ucPreset: .none,
            seed: 100
        )
        _ = try await service.generateImages(params)

        let rawBody = try #require(captured.get())
        let json = try #require(try JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
        #expect(json["prompt"] as? String == "1girl, blue eyes")
        #expect(json["negative_prompt"] as? String == "watermark")
    }
}

private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.withLock { value }
    }

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }
}

private final class RequestCapturingHTTPClient: HTTPClient {
    private let handler: @Sendable (URLRequest) throws -> (Data, Int)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, status) = try handler(request)
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        )
        return (data, response)
    }

    func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        let (data, response) = try await self.data(for: request)
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            continuation.yield(data)
            continuation.finish()
        }
        return (stream, response)
    }
}
