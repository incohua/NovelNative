import CoreGraphics
import Foundation
import ImageIO
import NovelCore
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import NovelNative

@MainActor
struct MultiVibeAndSketchAppTests {
    @Test("Multivibe 支持 16 张上限、自动归一化，且 GenerateModel.estimatedAnlas 反映第 5~16 张超额计费")
    func multiVibeSixteenSlotsNormalizeAndAnlas() async throws {
        let subscriptionJSON = """
            {
              "tier": 3,
              "active": true,
              "expiresAt": 2000000000,
              "trainingStepsLeft": {
                "fixedTrainingStepsLeft": 10000,
                "purchasedTrainingSteps": 0
              }
            }
            """
        let stubHTTP = MultiVibeStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(subscriptionJSON.utf8), response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-opus"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: stubHTTP)
        settings.load()
        await settings.refreshSubscription()
        #expect(settings.subscription?.isOpus == true)

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.selectModel(.v45Full)

        // 4 张已预编码 Vibe：Opus 免费阈值内 0 Anlas
        let fourVibes = (0..<4).map { idx in
            VibeSourceItem.fromEmbeddedVibeReference(
                VibeReference(encodedData: Data([UInt8(idx + 1)]), strength: 0.5),
                model: .v45Full,
                index: idx
            )
        }
        var draft = ReferenceDraft(mode: .vibe, vibeItems: fourVibes, normalizeVibeStrength: true)
        model.applyReferenceDraft(draft)
        #expect(model.referenceDraft.vibeItems.count == 4)
        #expect(model.params.normalizeVibeStrength == true)
        #expect(model.estimatedAnlas == 0)

        // 18 张截断至 16 张，超额 12 张 × 2 Anlas = 24 Anlas
        let eighteenVibes = (0..<18).map { idx in
            VibeSourceItem.fromEmbeddedVibeReference(
                VibeReference(encodedData: Data([UInt8(idx + 1)]), strength: 0.4),
                model: .v45Full,
                index: idx
            )
        }
        draft.vibeItems = eighteenVibes
        model.applyReferenceDraft(draft)
        #expect(model.referenceDraft.vibeItems.count == 16)
        #expect(model.estimatedAnlas == 24)
    }

    @Test("Vibe Mask 端到端发送 mask 与 crop_to_mask，且命中独立缓存键不与全图编码串缓存")
    func vibeMaskEndToEndEncodingAndCacheIsolation() async throws {
        let sourcePNG = try makeSolidPNG(width: 64, height: 64, red: 200, green: 120, blue: 80)
        let maskA = try makeGrayscaleMaskPNG(width: 64, height: 64, whiteLeftHalf: true)
        let maskB = try makeGrayscaleMaskPNG(width: 64, height: 64, whiteLeftHalf: false)

        // 缓存键隔离断言
        let itemPlain = VibeSourceItem(sourceImageData: sourcePNG, strength: 0.6, informationExtracted: 0.9)
        let itemMaskACrop = VibeSourceItem(
            sourceImageData: sourcePNG,
            strength: 0.6,
            informationExtracted: 0.9,
            maskData: maskA,
            cropToMask: true
        )
        let itemMaskANoCrop = VibeSourceItem(
            sourceImageData: sourcePNG,
            strength: 0.6,
            informationExtracted: 0.9,
            maskData: maskA,
            cropToMask: false
        )
        let itemMaskBCrop = VibeSourceItem(
            sourceImageData: sourcePNG,
            strength: 0.6,
            informationExtracted: 0.9,
            maskData: maskB,
            cropToMask: true
        )
        let keyPlain = try #require(itemPlain.encodingCacheKey(for: .v45Full))
        let keyACrop = try #require(itemMaskACrop.encodingCacheKey(for: .v45Full))
        let keyANoCrop = try #require(itemMaskANoCrop.encodingCacheKey(for: .v45Full))
        let keyBCrop = try #require(itemMaskBCrop.encodingCacheKey(for: .v45Full))
        #expect(Set([keyPlain, keyACrop, keyANoCrop, keyBCrop]).count == 4)

        // 端到端网络桩捕获 /ai/encode-vibe 请求体
        let recordedBodies = Mutex<[Data]>([])
        let stubHTTP = MultiVibeStubHTTPClient { request in
            let bodyData = request.httpBody ?? Data()
            recordedBodies.withLock { $0.append(bodyData) }
            let count = recordedBodies.withLock { $0.count }
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data([0xE0, UInt8(count)]), response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-test"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: stubHTTP)
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.selectModel(.v45Full)
        let service = try settings.makeActiveImageService()

        // 第 1 次：全图无遮罩编码
        model.applyReferenceDraft(ReferenceDraft(mode: .vibe, vibeItems: [itemPlain]))
        let firstResolved = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        #expect(firstResolved.count == 1)
        let firstBodies = recordedBodies.withLock { $0 }
        #expect(firstBodies.count == 1)
        let firstJSON = try #require(try JSONSerialization.jsonObject(with: firstBodies[0]) as? [String: Any])
        #expect(firstJSON["mask"] == nil)

        // 第 2 次：同一源图加 maskA + crop_to_mask=true，不能串命中全图缓存
        model.applyReferenceDraft(ReferenceDraft(mode: .vibe, vibeItems: [itemMaskACrop]))
        let maskedResolved = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        #expect(maskedResolved.count == 1)
        #expect(maskedResolved[0].encodedData != firstResolved[0].encodedData)
        let secondBodies = recordedBodies.withLock { $0 }
        #expect(secondBodies.count == 2)
        let secondJSON = try #require(try JSONSerialization.jsonObject(with: secondBodies[1]) as? [String: Any])
        #expect(secondJSON["mask"] as? String == maskA.base64EncodedString())
        #expect(secondJSON["crop_to_mask"] as? Bool == true)

        // 第 3 次：相同 maskA + crop_to_mask=true 再次调用应直接命中独立缓存，零额外请求
        let cachedMasked = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        #expect(cachedMasked[0].encodedData == maskedResolved[0].encodedData)
        #expect(recordedBodies.withLock { $0.count } == 2)
    }

    @Test("原图元数据内嵌 Vibe 一键套用后免重新编码（0 次网络请求）直接带入参考图")
    func importedMetadataEmbeddedVibesRestoreWithoutReencoding() async throws {
        let callCount = Mutex(0)
        let stubHTTP = MultiVibeStubHTTPClient { request in
            callCount.withLock { $0 += 1 }
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(), response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-test"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: stubHTTP)
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)

        let embedded = [
            VibeReference(encodedData: Data([0x12, 0x34]), strength: 0.7, informationExtracted: 0.9),
            VibeReference(encodedData: Data([0x56, 0x78]), strength: 0.4, informationExtracted: 0.8),
        ]
        let metadata = NovelImageMetadata(
            source: .pngTextChunk,
            model: .v45Full,
            prompt: "1girl, watercolor",
            vibeReferences: embedded,
            normalizeVibeStrength: true
        )
        model.applyImportedMetadata(metadata)

        #expect(model.referenceDraft.mode == .vibe)
        #expect(model.referenceDraft.vibeItems.count == 2)
        #expect(model.referenceDraft.normalizeVibeStrength == true)
        #expect(model.referenceDraft.vibeItems.allSatisfy { $0.isEncodingOnly })

        let service = try settings.makeActiveImageService()
        let resolved = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        #expect(callCount.withLock { $0 } == 0)
        #expect(resolved.map(\.encodedData) == [Data([0x12, 0x34]), Data([0x56, 0x78])])
        #expect(resolved.map(\.strength) == [0.7, 0.4])
    }

    @Test("画布外扩与 PencilKit 涂鸦合成输出严格对齐 64 倍数，且外扩蒙版精确区分保留区与外扩区")
    func outpaintAndSketchCompositeProduceAlignedDimensionsAndAccurateMask() throws {
        // 64 倍数对齐与上限边界验证
        #expect(OutpaintCanvasProcessor.alignedDimension(300) == 512)
        #expect(OutpaintCanvasProcessor.alignedDimension(835) == 832)
        #expect(OutpaintCanvasProcessor.alignedDimension(2_500) == 2_048)

        let sourcePNG = try makeSolidPNG(width: 512, height: 512, red: 60, green: 140, blue: 220)
        let margins = OutpaintMargins(top: 128, bottom: 64, left: 128, right: 128)
        let result = try #require(OutpaintCanvasProcessor.expandCanvas(sourceImageData: sourcePNG, margins: margins))

        #expect(result.width == 768)
        #expect(result.height == 704)
        #expect(result.width % 64 == 0)
        #expect(result.height % 64 == 0)

        let expandedDims = try #require(DataImageView.pixelDimensions(from: result.expandedImageData))
        let maskDims = try #require(DataImageView.pixelDimensions(from: result.maskImageData))
        #expect(expandedDims.width == 768 && expandedDims.height == 704)
        #expect(maskDims.width == 768 && maskDims.height == 704)

        // 像素级检查蒙版：外扩左上角应为白色 (255)，原图中心应为黑色 (0)
        let maskCG = try #require(DataImageView.decodeCGImage(from: result.maskImageData))
        let cornerGray = try sampleGrayPixel(in: maskCG, x: 16, y: 16)
        let centerGray = try sampleGrayPixel(in: maskCG, x: 384, y: 384)
        #expect(cornerGray == 255)
        #expect(centerGray == 0)

        // PencilKit 涂鸦合成与涂鸦区域蒙版验证
        let strokeCG = try makeCenterStrokeCGImage(width: 512, height: 512)
        let sketchComposite = try #require(
            OutpaintCanvasProcessor.renderSketchComposite(
                targetWidth: 530,
                targetHeight: 750,
                backgroundImageData: nil,
                drawingImage: strokeCG
            )
        )
        let sketchDims = try #require(DataImageView.pixelDimensions(from: sketchComposite))
        #expect(sketchDims.width == 512 && sketchDims.height == 768)

        let sketchMask = try #require(
            OutpaintCanvasProcessor.renderSketchMask(
                targetWidth: 512,
                targetHeight: 768,
                drawingImage: strokeCG
            )
        )
        let sketchMaskCG = try #require(DataImageView.decodeCGImage(from: sketchMask))
        #expect(try sampleGrayPixel(in: sketchMaskCG, x: 256, y: 384) == 255)
        #expect(try sampleGrayPixel(in: sketchMaskCG, x: 8, y: 8) == 0)

        // 挂载到 GenerateModel 后衔接 infill 完整状态
        let model = TestModelFactory.makeGenerateModel()
        model.referenceDraft.normalizeVibeStrength = true
        model.applySketchCanvasResult(
            imageData: result.expandedImageData,
            maskData: result.maskImageData,
            dimensions: (result.width, result.height)
        )
        #expect(model.params.resolvedAction == .infill)
        #expect(model.params.resolution.dimensions == (768, 704))
        #expect(model.referenceDraft.img2imgMaskData == result.maskImageData)
        #expect(model.referenceDraft.normalizeVibeStrength == false)
    }

    @Test("Outpaint 超 3,145,728 总像素上限时自动等比回落至合法 64 网格尺寸")
    func outpaintEnforcesMaxOutputPixelsCap() throws {
        // 1472×1472 四周各 +256 → 原始 1984×1984（3.94MP）必须回落至 <= 3,145,728
        let bigMargins = OutpaintMargins(top: 256, bottom: 256, left: 256, right: 256)
        let cappedSquare = OutpaintCanvasProcessor.alignedOutpaintSize(
            sourceWidth: 1_472,
            sourceHeight: 1_472,
            margins: bigMargins
        )
        #expect(cappedSquare.width % 64 == 0 && cappedSquare.height % 64 == 0)
        #expect(cappedSquare.width <= 2_048 && cappedSquare.height <= 2_048)
        #expect(cappedSquare.width * cappedSquare.height <= OutpaintCanvasProcessor.maxOutputPixels)

        // 1472×1600 四周各 +128 → 原始 1728×1856（3.21MP）必须回落至 <= 3,145,728
        let portraitCapped = OutpaintCanvasProcessor.alignedOutpaintSize(
            sourceWidth: 1_472,
            sourceHeight: 1_600,
            margins: OutpaintMargins(top: 128, bottom: 128, left: 128, right: 128)
        )
        #expect(portraitCapped.width % 64 == 0 && portraitCapped.height % 64 == 0)
        #expect(portraitCapped.width * portraitCapped.height <= OutpaintCanvasProcessor.maxOutputPixels)

        // 非 64 倍数底图在居中 aspect-fit 下与预览坐标系完全对齐
        let fitRect = OutpaintCanvasProcessor.aspectFitRect(
            imageWidth: 700,
            imageHeight: 1_000,
            in: CGRect(x: 0, y: 0, width: 704, height: 1_024)
        )
        #expect(abs(fitRect.width / fitRect.height - 0.7) < 0.001)
        #expect(abs(fitRect.midX - 352) < 0.001)
        #expect(abs(fitRect.midY - 512) < 0.001)
    }

    @Test("VibeMaskEditorView 对非方大图按统一比例等比缩放遮罩尺寸，不产生纵横比畸变")
    func vibeMaskEditorPreservesAspectRatioForNonSquareImages() {
        let portrait = VibeMaskEditorView.proportionalMaskSize(sourceWidth: 832, sourceHeight: 1_216)
        #expect(portrait.height == 1_024)
        #expect(abs(Double(portrait.width) / Double(portrait.height) - (832.0 / 1_216.0)) < 0.01)

        let landscape = VibeMaskEditorView.proportionalMaskSize(sourceWidth: 1_536, sourceHeight: 1_024)
        #expect(landscape.width == 1_024)
        #expect(abs(Double(landscape.width) / Double(landscape.height) - (1_536.0 / 1_024.0)) < 0.01)

        let small = VibeMaskEditorView.proportionalMaskSize(sourceWidth: 512, sourceHeight: 768)
        #expect(small.width == 512 && small.height == 768)
    }

    @Test("配方分享卡支持 6~16 张 Vibe 往返无截断，且元数据/带遮罩 Vibe 转存配方语义正确")
    func recipeCardSupportsSixteenVibesAndMetadataMaskedVibeDrafts() async throws {
        let recipeFiles = InMemoryImageFileStore()
        let galleryFiles = InMemoryImageFileStore()

        // 构造含 8 张预编码 Vibe 的配方，验证导出再导入不截断至 4 张
        var attachments: [StylePresetVibeAttachment] = []
        for idx in 0..<8 {
            let sourceItem = VibeSourceItem.fromEmbeddedVibeReference(
                VibeReference(encodedData: Data([0xA0, UInt8(idx + 1)]), strength: 0.55, informationExtracted: 0.9),
                model: .v45Full,
                index: idx
            )
            let preencoded = try #require(sourceItem.preencodedFile)
            let encodedBytes = try VibeTransferDocument.single(preencoded).encode()
            let fileName = "vibe-\(idx).naiv4vibe"
            try recipeFiles.saveImageData(encodedBytes, fileName: fileName)
            attachments.append(
                StylePresetVibeAttachment(
                    imageFileName: "",
                    strength: 0.55,
                    informationExtracted: 0.9,
                    displayName: "Vibe \(idx + 1)",
                    preencodedFileName: fileName,
                    preencodedModelKeys: preencoded.supportedModelKeys,
                    preencodedSignatures: preencoded.supportedEncodingSignatures,
                    isEncodingOnly: true
                )
            )
        }
        let preset = StylePreset(
            name: "八图多风格",
            positivePrompt: "watercolor, soft lighting",
            vibeAttachments: attachments
        )
        let cardPNG = try await RecipeShareCardRenderer.buildRecipeCardPNG(
            for: preset,
            galleryImageFiles: galleryFiles,
            recipeImageFiles: recipeFiles
        )
        let extracted = try RecipePNGCardCodec.extract(fromPNG: cardPNG)
        #expect(extracted.vibes.count == 8)

        // 原图元数据转存配方应保留内嵌 Vibe
        let metadata = NovelImageMetadata(
            source: .pngTextChunk,
            model: .v45Full,
            prompt: "1girl, impasto",
            vibeReferences: [
                VibeReference(encodedData: Data([0x11, 0x22]), strength: 0.65, informationExtracted: 0.85),
                VibeReference(encodedData: Data([0x33, 0x44]), strength: 0.45, informationExtracted: 0.95),
            ]
        )
        let draftFromMetadata = StylePresetDraft.fromImportedMetadata(metadata, coverImageData: nil)
        #expect(draftFromMetadata.vibeItems.count == 2)
        #expect(draftFromMetadata.vibeItems.allSatisfy { $0.isEncodingOnly && $0.hasPreencodedVector })

        // 当前生成页带区域遮罩的 Vibe 转存配方时应剥离旧的无遮罩预编码文件
        let sourcePNG = try makeSolidPNG(width: 64, height: 64, red: 100, green: 120, blue: 140)
        let maskPNG = try makeGrayscaleMaskPNG(width: 64, height: 64, whiteLeftHalf: true)
        let preencodedFile = VibeSourceItem.fromEmbeddedVibeReference(
            VibeReference(encodedData: Data([0x99]), strength: 0.6),
            model: .v45Full,
            index: 0
        ).preencodedFile
        let maskedItem = VibeSourceItem(
            sourceImageData: sourcePNG,
            preencodedFile: preencodedFile,
            strength: 0.6,
            informationExtracted: 1.0,
            maskData: maskPNG,
            cropToMask: true
        )
        let model = TestModelFactory.makeGenerateModel()
        model.referenceDraft = ReferenceDraft(mode: .vibe, vibeItems: [maskedItem])
        let draftFromCurrent = StylePresetDraft.fromCurrentGeneration(model: model)
        #expect(draftFromCurrent.vibeItems.count == 1)
        #expect(draftFromCurrent.vibeItems[0].preencodedFile == nil)
        #expect(draftFromCurrent.vibeItems[0].hasPreencodedVector == false)
    }

    // MARK: - Helpers

    private func makeSolidPNG(width: Int, height: Int, red: UInt8, green: UInt8, blue: UInt8) throws -> Data {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for idx in 0..<(width * height) {
            bytes[idx * 4] = red
            bytes[idx * 4 + 1] = green
            bytes[idx * 4 + 2] = blue
            bytes[idx * 4 + 3] = 255
        }
        let ctx = try #require(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        return try encodePNG(try #require(ctx.makeImage()))
    }

    private func makeGrayscaleMaskPNG(width: Int, height: Int, whiteLeftHalf: Bool) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let isWhite = whiteLeftHalf ? x < width / 2 : x >= width / 2
                bytes[y * width + x] = isWhite ? 255 : 0
            }
        }
        let ctx = try #require(
            CGContext(
                data: &bytes,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        )
        return try encodePNG(try #require(ctx.makeImage()))
    }

    private func makeCenterStrokeCGImage(width: Int, height: Int) throws -> CGImage {
        let ctx = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.setFillColor(CGColor(red: 1, green: 0.2, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: width / 3, y: height / 3, width: width / 3, height: height / 3))
        return try #require(ctx.makeImage())
    }

    private func sampleGrayPixel(in cgImage: CGImage, x: Int, y: Int) throws -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: cgImage.width * cgImage.height)
        let ctx = try #require(
            CGContext(
                data: &pixel,
                width: cgImage.width,
                height: cgImage.height,
                bitsPerComponent: 8,
                bytesPerRow: cgImage.width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        )
        ctx.setBlendMode(.copy)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        return pixel[y * cgImage.width + x]
    }

    private func encodePNG(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }
}

private nonisolated final class MultiVibeStubHTTPClient: HTTPClient, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}
