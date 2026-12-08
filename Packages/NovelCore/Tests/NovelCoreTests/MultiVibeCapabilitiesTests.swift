import Foundation
import Testing

@testable import NovelCore

struct MultiVibeCapabilitiesTests {
    @Test("Multivibe 放开至 16 张上限、超限截断，且 normalize_reference_strength_multiple 仅携带 Vibe 且开启时发送")
    func multiVibeCapAndNormalizeFlag() {
        #expect(VibeReference.maxCount == 16)
        #expect(VibeReference.freeReferenceCount == 4)

        let twentyVibes = (1...20).map { index in
            VibeReference(encodedData: Data([UInt8(index)]), strength: 0.5, informationExtracted: 0.8)
        }
        let params = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            vibeReferences: twentyVibes,
            normalizeVibeStrength: true
        )
        let wire = ImageGenerationRequest(params: params, defaultSeed: 1)
        #expect(wire.parameters.referenceImageMultiple?.count == 16)
        #expect(wire.parameters.referenceStrengthMultiple?.count == 16)
        #expect(wire.parameters.referenceInformationExtractedMultiple?.count == 16)
        #expect(wire.parameters.normalizeReferenceStrengthMultiple == true)

        // 无 Vibe 时即使开启 normalizeVibeStrength 也不发送该字段
        let noVibeWire = ImageGenerationRequest(
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl", normalizeVibeStrength: true),
            defaultSeed: 1
        )
        #expect(noVibeWire.parameters.normalizeReferenceStrengthMultiple == nil)

        // V5 不支持 Vibe，屏蔽参考数组与归一化字段
        let v5Wire = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl",
                vibeReferences: Array(twentyVibes.prefix(6)),
                normalizeVibeStrength: true
            ),
            defaultSeed: 1
        )
        #expect(v5Wire.parameters.referenceImageMultiple == nil)
        #expect(v5Wire.parameters.normalizeReferenceStrengthMultiple == nil)
    }

    @Test("AnlasCalculator 对 1~4 张 Vibe 免费、第 5~16 张按每张样本 +2 Anlas 精准计费")
    func anlasCalculatorMultiVibeOveragePricing() {
        func makeParams(vibeCount: Int, samples: Int) -> ImageGenerationParams {
            let vibes = (0..<vibeCount).map { idx in
                VibeReference(encodedData: Data([UInt8(idx + 1)]))
            }
            return ImageGenerationParams(
                model: .v45Full,
                prompt: "1girl",
                resolution: .normalPortrait,
                steps: 28,
                sampleCount: samples,
                vibeReferences: vibes
            )
        }

        // Opus 单张免费阈值内：1~4 张 Vibe 无超额费
        #expect(AnlasCalculator.estimateCost(for: makeParams(vibeCount: 1, samples: 1), isOpus: true) == 0)
        #expect(AnlasCalculator.estimateCost(for: makeParams(vibeCount: 4, samples: 1), isOpus: true) == 0)

        // 第 5 张起每多 1 张 +2 Anlas（乘以生成张数）
        #expect(AnlasCalculator.estimateCost(for: makeParams(vibeCount: 5, samples: 1), isOpus: true) == 2)
        #expect(AnlasCalculator.estimateCost(for: makeParams(vibeCount: 6, samples: 1), isOpus: true) == 4)
        #expect(AnlasCalculator.estimateCost(for: makeParams(vibeCount: 16, samples: 1), isOpus: true) == 24)
        // 超过 16 张按 16 张上限截断
        #expect(AnlasCalculator.estimateCost(for: makeParams(vibeCount: 20, samples: 1), isOpus: true) == 24)

        // 逐张串行生图（3 张）+ 6 张预编码 Vibe（超额 2 张 -> 每张 +4 -> 共 12 Anlas）+ 1 张未缓存编码（+2）= 14 Anlas
        #expect(
            AnlasCalculator.estimateSequentialCost(
                for: makeParams(vibeCount: 6, samples: 3),
                isOpus: true,
                uncachedVibeCount: 1
            ) == 14
        )

        // 通过显式 activeVibeCount 估算（供生图前草稿预览费用）
        let emptyVibeParams = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 2
        )
        #expect(
            AnlasCalculator.estimateSequentialCost(
                for: emptyVibeParams,
                isOpus: true,
                uncachedVibeCount: 0,
                activeVibeCount: 7
            ) == 12
        )
    }

    @Test("EncodeVibeRequest 正确序列化 mask、crop_to_mask、focus_seed 与 info_extract_seed")
    func encodeVibeMaskAndSeedsSerialization() throws {
        let req = EncodeVibeRequest(
            imageData: Data([0x10, 0x20]),
            model: .v45Full,
            informationExtracted: 0.85,
            maskData: Data([0xFF, 0x00]),
            cropToMask: true,
            focusSeed: 42,
            infoExtractSeed: 99
        )
        let encoded = try JSONEncoder().encode(req)
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["image"] as? String == Data([0x10, 0x20]).base64EncodedString())
        #expect(object["mask"] as? String == Data([0xFF, 0x00]).base64EncodedString())
        #expect(object["crop_to_mask"] as? Bool == true)
        #expect(object["focus_seed"] as? Int == 42)
        #expect(object["info_extract_seed"] as? Int == 99)
    }

    @Test("NovelImageMetadataParser 无损还原原图 PNG 元数据中内嵌的多条 Vibe 向量、强度、提取度与归一化标志")
    func metadataParserRestoresEmbeddedVibeReferences() throws {
        let vibe1 = Data([0xAA, 0xBB, 0xCC])
        let vibe2 = Data([0x11, 0x22, 0x33, 0x44])
        let commentObject: [String: Any] = [
            "model": "nai-diffusion-4-5-full",
            "params_version": 3,
            "prompt": "1girl, watercolor",
            "uc": "",
            "width": 832,
            "height": 1216,
            "steps": 28,
            "scale": 5.0,
            "seed": 123,
            "reference_image_multiple": [
                vibe1.base64EncodedString(),
                vibe2.base64EncodedString(),
            ],
            "reference_strength_multiple": [0.75, 0.35],
            "reference_information_extracted_multiple": [0.95, 0.6],
            "normalize_reference_strength_multiple": true,
        ]
        let commentData = try JSONSerialization.data(withJSONObject: commentObject)
        let commentText = try #require(String(data: commentData, encoding: .utf8))
        let pngData = makeSyntheticPNGWithComment(commentText)

        let parsed = try NovelImageMetadataParser.parse(from: pngData)
        #expect(parsed.vibeReferences.count == 2)
        #expect(parsed.vibeReferences[0].encodedData == vibe1)
        #expect(parsed.vibeReferences[0].strength == 0.75)
        #expect(parsed.vibeReferences[0].informationExtracted == 0.95)
        #expect(parsed.vibeReferences[1].encodedData == vibe2)
        #expect(parsed.vibeReferences[1].strength == 0.35)
        #expect(parsed.vibeReferences[1].informationExtracted == 0.6)
        #expect(parsed.normalizeVibeStrength == true)

        let restored = parsed.toImageGenerationParams()
        #expect(restored.vibeReferences == parsed.vibeReferences)
        #expect(restored.normalizeVibeStrength == true)
    }

    // MARK: - Helpers

    private func makeSyntheticPNGWithComment(_ comment: String) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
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
