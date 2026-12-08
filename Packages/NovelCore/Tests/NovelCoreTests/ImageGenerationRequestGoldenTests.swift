import Foundation
import Testing

@testable import NovelCore

struct ImageGenerationRequestGoldenTests {
    @Test("黄金快照：V4.5 多角色坐标与流式请求契约一致")
    func matchesV45MultiCharacterGoldenJSON() throws {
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
            outputFormat: .png,
            characterPrompts: [
                CharacterPrompt(
                    prompt: "blue dress",
                    negativePrompt: "hat",
                    center: PromptCoordinates(x: 0.3, y: 0.5),
                    isEnabled: true
                ),
                CharacterPrompt(
                    prompt: "ignored character",
                    isEnabled: false
                ),
            ]
        )

        let request = ImageGenerationRequest(params: params, stream: .sse)
        try assertMatchesGolden(request, fixtureName: "golden_request_v45_multi_character")
    }

    @Test("黄金快照：V5 Medium 自动收敛步数/采样器并剥离不兼容字段")
    func matchesV5MediumConstraintsGoldenJSON() throws {
        let params = ImageGenerationParams(
            model: .v5FullMedium,
            prompt: "cat",
            negativePrompt: "custom uc",
            qualityToggle: true,
            ucPreset: .light,
            resolution: .normalPortrait,
            steps: 32,
            scale: 5.0,
            cfgRescale: 0.4,
            sampler: .dpmpp2M,
            noiseSchedule: .exponential,
            seed: 77,
            sampleCount: 1,
            outputFormat: .png,
            dynamicThresholding: true,
            skipCfgAboveSigma: 19.0,
            vibeReferences: [VibeReference(encodedData: Data([0x01, 0x02]), strength: 0.7)]
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v5_medium_constraints")
    }

    @Test("黄金快照：V4.5 局部重绘结合 Vibe 参考图映射契约一致")
    func matchesV45InpaintVibeGoldenJSON() throws {
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "red ribbon",
            negativePrompt: "",
            qualityToggle: false,
            ucPreset: .none,
            resolution: .normalSquare,
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .dpmpp2M,
            noiseSchedule: .karras,
            seed: 42,
            sampleCount: 1,
            outputFormat: .webp,
            img2img: Img2ImgParameters(
                sourceImageData: Data([0x10, 0x20]),
                maskData: Data([0x30, 0x40]),
                strength: 0.65,
                noise: 0.1,
                extraNoiseSeed: 99,
                colorCorrect: true
            ),
            vibeReferences: [
                VibeReference(
                    encodedData: Data([0xAA, 0xBB]),
                    strength: 0.6,
                    informationExtracted: 0.8
                )
            ]
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v45_inpaint_vibe")
    }

    @Test("黄金快照：V5 精准参考矩阵含服装、同装偏好、超 1 与负值强度且固定 secondary=0")
    func matchesV5PreciseReferenceGoldenJSON() throws {
        let params = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl, city lights",
            negativePrompt: "",
            qualityTagPreset: .standard,
            ucPreset: .heavy,
            resolution: .normalPortrait,
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 505,
            sampleCount: 1,
            outputFormat: .png,
            directorReferences: [
                DirectorReference(imageData: Data([0x01]), kind: .characterMainOutfit, strength: 1.5, fidelity: 0.4),
                DirectorReference(
                    imageData: Data([0x02]),
                    kind: .characterAndStyleAnyOutfit,
                    strength: 1.0,
                    fidelity: 0.2
                ),
                DirectorReference(imageData: Data([0x03]), kind: .style, strength: 2.5, fidelity: 0.9),
                DirectorReference(imageData: Data([0x04]), kind: .costume, strength: -0.5, fidelity: 0.5),
                DirectorReference(
                    imageData: Data([0x05]),
                    kind: .character,
                    strength: 1.0,
                    fidelity: 1.0,
                    isEnabled: false
                ),
            ]
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v5_precise_reference")
    }

    @Test("黄金快照：V5 Max Enhance 输出 upscaled_enhance、upscale.declared_blur_sigma 并保留输入宽高")
    func matchesV5MaxEnhanceGoldenJSON() throws {
        let params = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl, golden hour",
            negativePrompt: "",
            qualityTagPreset: .standard,
            ucPreset: .heavy,
            resolution: .normalPortrait,
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 777,
            sampleCount: 1,
            outputFormat: .png,
            img2img: Img2ImgParameters(
                sourceImageData: Data([0x01, 0x02, 0x03]),
                strength: 0.5,
                noise: 0.0,
                colorCorrect: true,
                upscaledEnhance: true,
                upscaleBlurSigma: 0.34
            )
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v5_max_enhance")
    }

    @Test("黄金快照：V5 创作能力综合（Background 数据集、透明背景、自由坐标角色与自动多语种 Text:）")
    func matchesV5CreationCapabilitiesGoldenJSON() throws {
        let params = ImageGenerationParams(
            model: .v5Full,
            datasetMode: .background,
            prompt: "sunlit cafe, sign reading \"OPEN\"",
            negativePrompt: "",
            qualityTagPreset: .standard,
            ucPreset: .heavy,
            resolution: .normalPortrait,
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 808,
            sampleCount: 1,
            outputFormat: .png,
            characterPrompts: [
                CharacterPrompt(
                    prompt: "girl holding card 「欢迎光临」",
                    center: PromptCoordinates(x: 0.12, y: 0.24)
                ),
                CharacterPrompt(
                    prompt: "boy saying 『こんにちは』",
                    center: PromptCoordinates(x: 0.87, y: 0.76)
                ),
            ],
            autoCharacterPositions: false,
            transparentBackground: true,
            autoTextRendering: true
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v5_creation_capabilities")
    }

    @Test("黄金快照：V4.5 Multivibe（6 张）+ normalize_reference_strength_multiple 契约一致")
    func matchesV45MultiVibeGoldenJSON() throws {
        let vibes: [VibeReference] = [
            VibeReference(encodedData: Data([0x01]), strength: 0.6, informationExtracted: 1.0),
            VibeReference(encodedData: Data([0x02]), strength: 0.5, informationExtracted: 0.9),
            VibeReference(encodedData: Data([0x03]), strength: 0.4, informationExtracted: 0.8),
            VibeReference(encodedData: Data([0x04]), strength: 0.4, informationExtracted: 0.7),
            VibeReference(encodedData: Data([0x05]), strength: 0.3, informationExtracted: 0.6),
            VibeReference(encodedData: Data([0x06]), strength: 0.2, informationExtracted: 0.5),
        ]
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, stained glass",
            negativePrompt: "",
            qualityToggle: true,
            ucPreset: .heavy,
            resolution: .normalPortrait,
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 909,
            sampleCount: 1,
            outputFormat: .png,
            vibeReferences: vibes,
            normalizeVibeStrength: true
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v45_multivibe")
    }

    @Test("黄金快照：V5 Full Medium 携多条精准参考自动升档 V5 Full 并保留 97 档桶宽高与多类组合")
    func matchesV5MediumPreciseReferenceGoldenJSON() throws {
        let bucket = PreciseReferenceBucket.v5TargetSize(width: 1_920, height: 1_080)
        #expect(bucket.width == 1_344 && bucket.height == 768)

        let params = ImageGenerationParams(
            model: .v5FullMedium,
            prompt: "1girl, rooftop sunset",
            negativePrompt: "",
            qualityTagPreset: .standard,
            ucPreset: .heavy,
            resolution: .custom(width: bucket.width, height: bucket.height),
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .dpmpp2M,
            noiseSchedule: .karras,
            seed: 1001,
            sampleCount: 1,
            outputFormat: .png,
            directorReferences: [
                DirectorReference(imageData: Data([0x01]), kind: .characterMainOutfit, strength: 1.2, fidelity: 0.6),
                DirectorReference(imageData: Data([0x02]), kind: .style, strength: 1.8, fidelity: 0.9),
                DirectorReference(imageData: Data([0x03]), kind: .costume, strength: 0.9, fidelity: 0.4),
            ]
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v5_medium_precise_reference")
    }

    @Test("黄金快照：V4.5 Multivibe（6 张）归一化与 img2img 联合请求契约一致")
    func matchesV45MultiVibeWithImg2ImgGoldenJSON() throws {
        let vibes: [VibeReference] = [
            VibeReference(encodedData: Data([0x01]), strength: 0.6, informationExtracted: 1.0),
            VibeReference(encodedData: Data([0x02]), strength: 0.5, informationExtracted: 0.9),
            VibeReference(encodedData: Data([0x03]), strength: 0.4, informationExtracted: 0.8),
            VibeReference(encodedData: Data([0x04]), strength: 0.4, informationExtracted: 0.7),
            VibeReference(encodedData: Data([0x05]), strength: 0.3, informationExtracted: 0.6),
            VibeReference(encodedData: Data([0x06]), strength: 0.2, informationExtracted: 0.5),
        ]
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, autumn forest",
            negativePrompt: "",
            qualityToggle: true,
            ucPreset: .heavy,
            resolution: .normalPortrait,
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 2001,
            sampleCount: 1,
            outputFormat: .png,
            img2img: Img2ImgParameters(
                sourceImageData: Data([0x10, 0x20]),
                strength: 0.55,
                noise: 0.05,
                extraNoiseSeed: 2002,
                colorCorrect: true
            ),
            vibeReferences: vibes,
            normalizeVibeStrength: true
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v45_multivibe_img2img")
    }

    @Test("黄金快照：V5 自动 Text: 渲染剥离禁用标签与禁用角色引号，同时保留透明背景与 Background 模式")
    func matchesV5TextTransparentEdgeGoldenJSON() throws {
        let params = ImageGenerationParams(
            model: .v5Full,
            datasetMode: .background,
            prompt: #"abandoned train station, /* disabled "NO" */, poster "EXIT""#,
            negativePrompt: "",
            qualityTagPreset: .standard,
            ucPreset: .heavy,
            resolution: .normalPortrait,
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 3001,
            sampleCount: 1,
            outputFormat: .png,
            characterPrompts: [
                CharacterPrompt(
                    prompt: #"guide holding "欢迎""#,
                    center: PromptCoordinates(x: 0.25, y: 0.6),
                    isEnabled: true
                ),
                CharacterPrompt(
                    prompt: #"hidden "SECRET""#,
                    center: PromptCoordinates(x: 0.75, y: 0.5),
                    isEnabled: false
                ),
            ],
            autoCharacterPositions: false,
            transparentBackground: true,
            autoTextRendering: true
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v5_text_transparent_edge")
    }

    @Test("黄金快照：V4.5 Enhance 1.5x 请求保留放大宽高且不误发 V5 专属 upscaled_enhance 字段")
    func matchesV45EnhanceScaledGoldenJSON() throws {
        let scaled = MaxEnhanceGeometry.scaled15xResolution(inputWidth: 832, inputHeight: 1_216)
        #expect(scaled.width == 1_280 && scaled.height == 1_856)

        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl, sunlit library",
            negativePrompt: "",
            qualityToggle: true,
            ucPreset: .heavy,
            resolution: .custom(width: scaled.width, height: scaled.height),
            steps: 28,
            scale: 5.0,
            cfgRescale: 0.0,
            sampler: .eulerAncestral,
            noiseSchedule: .karras,
            seed: 4001,
            sampleCount: 1,
            outputFormat: .png,
            img2img: Img2ImgParameters(
                sourceImageData: Data([0x0A, 0x0B]),
                strength: 0.4,
                noise: 0.1,
                colorCorrect: true,
                upscaledEnhance: true,
                upscaleBlurSigma: 0.35
            )
        )

        let request = ImageGenerationRequest(params: params, stream: nil)
        try assertMatchesGolden(request, fixtureName: "golden_request_v45_enhance_scaled")
    }

    private func assertMatchesGolden(
        _ request: ImageGenerationRequest,
        fixtureName: String
    ) throws {
        let encodedData = try JSONEncoder().encode(request)
        let actualJSON = try JSONDecoder().decode(JSONValue.self, from: encodedData)

        let fixtureURL = try #require(
            Bundle.module.url(forResource: fixtureName, withExtension: "json")
        )
        let fixtureData = try Data(contentsOf: fixtureURL)
        let expectedJSON = try JSONDecoder().decode(JSONValue.self, from: fixtureData)

        let diffs = diffJSON(actual: actualJSON, expected: expectedJSON, path: "$")
        #expect(
            diffs.isEmpty,
            "请求体与黄金快照 \(fixtureName).json 不一致：\n\(diffs.joined(separator: "\n"))"
        )
    }
}

/// 用于键序无关结构化比对的通用 JSON 树节点。
private enum JSONValue: Decodable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let integer = try? container.decode(Int64.self) {
            self = .number(Double(integer))
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "不支持的 JSON 值类型"
            )
        }
    }
}

private func diffJSON(actual: JSONValue, expected: JSONValue, path: String) -> [String] {
    switch (actual, expected) {
    case (.null, .null):
        return []
    case (.bool(let lhs), .bool(let rhs)):
        return lhs == rhs ? [] : ["\(path): expected bool \(rhs), got \(lhs)"]
    case (.number(let lhs), .number(let rhs)):
        return abs(lhs - rhs) <= 1e-9 ? [] : ["\(path): expected number \(rhs), got \(lhs)"]
    case (.string(let lhs), .string(let rhs)):
        return lhs == rhs ? [] : ["\(path): expected string \(rhs.debugDescription), got \(lhs.debugDescription)"]
    case (.array(let lhs), .array(let rhs)):
        var diffs: [String] = []
        if lhs.count != rhs.count {
            diffs.append("\(path): expected array count \(rhs.count), got \(lhs.count)")
        }
        let sharedCount = min(lhs.count, rhs.count)
        for index in 0..<sharedCount {
            diffs.append(contentsOf: diffJSON(actual: lhs[index], expected: rhs[index], path: "\(path)[\(index)]"))
        }
        return diffs
    case (.object(let lhs), .object(let rhs)):
        var diffs: [String] = []
        let allKeys = Set(lhs.keys).union(rhs.keys).sorted()
        for key in allKeys {
            let childPath = "\(path).\(key)"
            switch (lhs[key], rhs[key]) {
            case (.some(let actualValue), .some(let expectedValue)):
                diffs.append(contentsOf: diffJSON(actual: actualValue, expected: expectedValue, path: childPath))
            case (.none, .some):
                diffs.append("\(childPath): missing expected key")
            case (.some, .none):
                diffs.append("\(childPath): unexpected extra key")
            case (.none, .none):
                break
            }
        }
        return diffs
    default:
        return ["\(path): type mismatch (expected \(expected), got \(actual))"]
    }
}
