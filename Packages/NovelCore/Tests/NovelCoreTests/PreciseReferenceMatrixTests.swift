import Foundation
import Testing

@testable import NovelCore

struct PreciseReferenceMatrixTests {
    private static let samplePNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="

    @Test("V5 97 档比例桶选桶与 cover 等比覆盖缩放算法对齐官方客户端")
    func v5BucketSelectionAndCoverScaling() {
        #expect(PreciseReferenceBucket.v5Buckets.count == 97)

        let square = PreciseReferenceBucket.v5TargetSize(width: 900, height: 900)
        #expect(square == (1_024, 1_024))

        let portrait = PreciseReferenceBucket.v5TargetSize(width: 832, height: 1_216)
        #expect(portrait == (832, 1_216))

        let landscape = PreciseReferenceBucket.v5TargetSize(width: 1_216, height: 832)
        #expect(landscape == (1_216, 832))

        let ultraTall = PreciseReferenceBucket.v5TargetSize(width: 100, height: 5_000)
        #expect(ultraTall == (256, 4_096))

        let ultraWide = PreciseReferenceBucket.v5TargetSize(width: 5_000, height: 100)
        #expect(ultraWide == (4_096, 256))

        // Cover 缩放保证两轴均不小于目标尺寸
        let cover = PreciseReferenceBucket.coverScaleSize(
            sourceWidth: 1_000,
            sourceHeight: 1_500,
            targetWidth: 832,
            targetHeight: 1_216
        )
        #expect(cover.width >= 832 && cover.height >= 1_216)
        #expect(cover.width == 832 || cover.height == 1_216)
    }

    @Test("V5 Medium 带启用精准参考时自动升级为 V5 Full，V5 局部重绘屏蔽参考，V4.5 支持重绘参考与类别降级")
    func enforcesModelCapabilityMatrix() {
        // V5 Medium 携带启用的精准参考 → 自动升级为 V5 Full 通常模式
        let v5MediumWithRef = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5FullMedium,
                prompt: "1girl",
                negativePrompt: "custom uc",
                steps: 28,
                sampler: .dpmpp2M,
                directorReferences: [
                    DirectorReference(imageData: Data([0x01]), kind: .costume, strength: 2.0, fidelity: 0.3)
                ]
            ),
            defaultSeed: 1
        )
        #expect(v5MediumWithRef.model == "nai-diffusion-5-full")
        #expect(v5MediumWithRef.parameters.steps == 28)
        #expect(v5MediumWithRef.parameters.sampler == "k_dpmpp_2m")
        #expect(v5MediumWithRef.parameters.directorReferenceDescriptions?.first?.caption.baseCaption == "costume")
        #expect(v5MediumWithRef.parameters.directorReferenceStrengthValues == [2.0])
        #expect(v5MediumWithRef.parameters.directorReferenceSecondaryStrengthValues == [0.0])

        // V5 局部重绘（infill）暂不支持精准参考
        let v5InpaintWithRef = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v5Full,
                prompt: "1girl",
                img2img: Img2ImgParameters(sourceImageData: Data([0xAA]), maskData: Data([0xBB])),
                directorReferences: [
                    DirectorReference(imageData: Data([0x01]), kind: .character, strength: 1.5)
                ]
            ),
            defaultSeed: 2
        )
        #expect(v5InpaintWithRef.action == .infill)
        #expect(v5InpaintWithRef.parameters.directorReferenceImages == nil)

        // V4.5 局部重绘支持 Reference Inpainting：保留 style，降级 character_mainoutfit -> character，过滤 costume
        let v45InpaintRefs = ImageGenerationRequest(
            params: ImageGenerationParams(
                model: .v45Full,
                prompt: "red dress",
                img2img: Img2ImgParameters(sourceImageData: Data([0xAA]), maskData: Data([0xBB])),
                directorReferences: [
                    DirectorReference(imageData: Data([0x01]), kind: .style, strength: 0.8, fidelity: 0.75),
                    DirectorReference(
                        imageData: Data([0x02]),
                        kind: .characterMainOutfit,
                        strength: 0.9,
                        fidelity: 0.6
                    ),
                    DirectorReference(imageData: Data([0x03]), kind: .costume, strength: 1.0, fidelity: 1.0),
                ]
            ),
            defaultSeed: 3
        )
        #expect(v45InpaintRefs.action == .infill)
        #expect(v45InpaintRefs.model == "nai-diffusion-4-5-full-inpainting")
        #expect(
            v45InpaintRefs.parameters.directorReferenceDescriptions?.map(\.caption.baseCaption)
                == ["style", "character"]
        )
        #expect(v45InpaintRefs.parameters.directorReferenceSecondaryStrengthValues == [0.25, 0.4])

        // 超过 16 张时截断至最多 16 张
        let twentyRefs = (0..<20).map { idx in
            DirectorReference(imageData: Data([UInt8(idx)]), kind: .style, strength: 1.0)
        }
        let capped = ImageGenerationRequest(
            params: ImageGenerationParams(model: .v5Full, prompt: "1girl", directorReferences: twentyRefs),
            defaultSeed: 4
        )
        #expect(capped.parameters.directorReferenceImages?.count == 16)
    }

    @Test("官方 reference_images.zip 支持多图编码、重名去重、enabled 状态保留、负值强度与非法归档拦截")
    func encodesAndDecodesPreciseReferenceDocument() throws {
        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let doc = PreciseReferenceDocument(entries: [
            PreciseReferenceEntry(
                filename: "ref.png",
                enabled: true,
                reference: DirectorReference(
                    imageData: pngData,
                    kind: .characterMainOutfit,
                    strength: 2.25,
                    fidelity: 1.0,
                    informationExtracted: 1.0,
                    isEnabled: true
                )
            ),
            PreciseReferenceEntry(
                filename: "ref.png",
                enabled: false,
                reference: DirectorReference(
                    imageData: pngData,
                    kind: .costume,
                    strength: -0.75,
                    fidelity: 0.5,
                    informationExtracted: 0.8,
                    isEnabled: false
                )
            ),
        ])

        let zipData = try doc.encode()
        let decoded = try PreciseReferenceDocument.decode(from: zipData)
        #expect(decoded.entries.count == 2)
        #expect(decoded.entries[0].filename == "ref.png")
        #expect(decoded.entries[1].filename == "ref_2.png")
        #expect(decoded.entries[0].enabled == true)
        #expect(decoded.entries[1].enabled == false)
        #expect(decoded.entries[0].reference.kind == .characterMainOutfit)
        #expect(decoded.entries[0].reference.strength == 2.25)
        #expect(decoded.entries[1].reference.kind == .costume)
        #expect(decoded.entries[1].reference.strength == -0.75)
        #expect(decoded.entries[1].reference.isEnabled == false)

        // 缺少 metadata.json
        let noManifestZip = try TestZipBuilder.build(entries: [
            (name: "only.png", data: pngData, method: 0)
        ])
        #expect(throws: PreciseReferenceDocumentError.missingManifest) {
            _ = try PreciseReferenceDocument.decode(from: noManifestZip)
        }

        // 路径穿越文件名
        let badManifest = Data(
            """
            [{"filename":"../evil.png","description":"style","information_extracted":1,"fidelity":1,"strength":1}]
            """.utf8
        )
        let traversalZip = try TestZipBuilder.build(entries: [
            (name: "metadata.json", data: badManifest, method: 8),
            (name: "only.png", data: pngData, method: 0),
        ])
        #expect(throws: PreciseReferenceDocumentError.invalidFilename(index: 0)) {
            _ = try PreciseReferenceDocument.decode(from: traversalZip)
        }
    }

    @Test("AnlasCalculator 同步计入 V5 精准参考每张 +5 Anlas、保留 Opus 首张基础优惠并忽略禁用项")
    func calculatesV5AndV45PreciseReferenceCosts() {
        let refs = [
            DirectorReference(imageData: Data([0x01]), kind: .characterMainOutfit, strength: 1.5, isEnabled: true),
            DirectorReference(imageData: Data([0x02]), kind: .costume, strength: 1.0, isEnabled: true),
            DirectorReference(imageData: Data([0x03]), kind: .style, strength: 1.0, isEnabled: false),
        ]

        // Opus + V5 Full 单张 832x1216 28步：基础生成 0 + 2 张启用参考 * 5 = 10
        let v5Single = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1,
            directorReferences: refs
        )
        #expect(AnlasCalculator.estimateCost(for: v5Single, isOpus: true) == 10)
        #expect(AnlasCalculator.estimateSequentialCost(for: v5Single, isOpus: true) == 10)

        // Opus + V5 Full 3 张串行：每张基础免费 0，精准参考 2 * 5 * 3 = 30
        var v5Batch = v5Single
        v5Batch.sampleCount = 3
        #expect(AnlasCalculator.estimateSequentialCost(for: v5Batch, isOpus: true) == 30)

        // 非 Opus + V5 Full 单张：基础价 + 10
        let v5Plain = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1
        )
        let baseNonOpus = AnlasCalculator.estimateCost(for: v5Plain, isOpus: false)
        #expect(AnlasCalculator.estimateCost(for: v5Single, isOpus: false) == baseNonOpus + 10)

        // V4.5 下 .costume 被过滤、disabled 被忽略，仅计入 1 张 .characterMainOutfit -> +5
        let v45Single = ImageGenerationParams(
            model: .v45Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1,
            directorReferences: refs
        )
        #expect(AnlasCalculator.estimateCost(for: v45Single, isOpus: true) == 5)

        // V5 局部重绘屏蔽精准参考，附加费为 0
        let v5Infill = ImageGenerationParams(
            model: .v5Full,
            prompt: "1girl",
            resolution: .normalPortrait,
            steps: 28,
            sampleCount: 1,
            img2img: Img2ImgParameters(sourceImageData: Data([0xAA]), maskData: Data([0xBB])),
            directorReferences: refs
        )
        #expect(AnlasCalculator.estimateCost(for: v5Infill, isOpus: true) == 0)
    }
}
