import CoreGraphics
import Foundation
import ImageIO
import NovelCore
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import NovelNative

/// 覆盖路线图全面代码审查识别的 P0/P1 跨模块高风险组合路径回归测试。
@MainActor
struct RoadmapAuditRegressionTests {
    @Test("P0-2：添加 Vibe 后切至图生图 Tab 选底图，不静默丢弃 Vibe 与归一化开关，且计费与发包同步生效")
    func vibeCoexistsWithImg2ImgRegardlessOfReferenceDraftTabMode() async throws {
        let sourcePNG = try makeSolidPNG(width: 64, height: 64, red: 180, green: 90, blue: 120)
        let basePNG = try makeSolidPNG(width: 64, height: 64, red: 50, green: 100, blue: 150)

        let encodeCallCount = Mutex(0)
        let stubHTTP = AuditStubHTTPClient { request in
            let path = request.url?.path ?? ""
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            if path.contains("encode-vibe") {
                let idx = encodeCallCount.withLock { count -> Int in
                    count += 1
                    return count
                }
                return (Data([0xB0, UInt8(idx)]), response)
            }
            return (Data(), response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-test"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: stubHTTP)
        settings.load()

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.selectModel(.v45Full)

        // 1. 先加 2 张未缓存 Vibe 并开启自动归一化，然后模拟切到 img2img Tab 选底图
        let draft = ReferenceDraft(
            mode: .img2img,
            img2imgSourceData: basePNG,
            img2imgStrength: 0.65,
            vibeItems: [
                VibeSourceItem(sourceImageData: sourcePNG, strength: 0.6, informationExtracted: 0.9),
                VibeSourceItem(sourceImageData: basePNG, strength: 0.5, informationExtracted: 0.8),
            ],
            normalizeVibeStrength: true
        )
        model.applyReferenceDraft(draft)

        #expect(model.referenceDraft.mode == .img2img)
        #expect(model.referenceDraft.vibeItems.count == 2)
        #expect(model.params.normalizeVibeStrength == true)
        #expect(model.params.img2img?.sourceImageData == basePNG)
        #expect(model.activeReferenceCount == 2)

        // 2. 实际编码解析仍应触发 2 次 encode-vibe 而不被 .img2img Tab 屏蔽
        let service = try settings.makeActiveImageService()
        let resolved = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        #expect(resolved.count == 2)
        #expect(encodeCallCount.withLock { $0 } == 2)

        // 3. 清除参考图时同步重置 normalizeVibeStrength
        model.clearReferenceImages()
        #expect(model.referenceDraft.normalizeVibeStrength == false)
        #expect(model.params.normalizeVibeStrength == false)
    }

    @Test("P0-3：精准参考全部停用（isEnabled=false）时，激活配方的 Vibe 不被误吞")
    func disabledPreciseReferenceDoesNotSwallowRecipeVibes() async throws {
        let recipeFiles = InMemoryImageFileStore()
        let sourceItem = VibeSourceItem.fromEmbeddedVibeReference(
            VibeReference(encodedData: Data([0xCA, 0xFE]), strength: 0.65, informationExtracted: 0.9),
            model: .v45Full,
            index: 0
        )
        let preencoded = try #require(sourceItem.preencodedFile)
        let fileName = "recipe-vibe.naiv4vibe"
        try recipeFiles.saveImageData(try VibeTransferDocument.single(preencoded).encode(), fileName: fileName)

        let preset = StylePreset(
            name: "水彩配方",
            positivePrompt: "watercolor",
            vibeAttachments: [
                StylePresetVibeAttachment(
                    imageFileName: "",
                    strength: 0.65,
                    informationExtracted: 0.9,
                    displayName: "水彩",
                    preencodedFileName: fileName,
                    preencodedModelKeys: preencoded.supportedModelKeys,
                    preencodedSignatures: preencoded.supportedEncodingSignatures,
                    isEncodingOnly: true
                )
            ]
        )
        let store = StylePresetStore.inMemory([preset])
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-test"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials)
        settings.load()

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            recipeImageFiles: recipeFiles,
            stylePresetStore: store
        )
        model.selectModel(.v45Full)
        model.activeStylePresetID = preset.id

        // 挂载一条已停用的精准参考（isEnabled = false）
        let disabledPrecise = PreciseReferenceItem(
            sourceImageData: Data([0x01, 0x02]),
            category: .character,
            isEnabled: false
        )
        model.applyReferenceDraft(ReferenceDraft(mode: .character, preciseItems: [disabledPrecise]))
        #expect(model.params.directorReferences.count == 1)
        #expect(model.params.directorReferences[0].isEnabled == false)

        let effective = model.effectiveVibeSourceItems(for: model.params)
        #expect(effective.count == 1)

        let service = try settings.makeActiveImageService()
        let resolved = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        #expect(resolved.count == 1)
        #expect(resolved[0].encodedData == Data([0xCA, 0xFE]))
    }

    @Test("P0-4：Enhance 合并当前激活画风配方并剥离未规整的脏参考图")
    func enhanceMergesActiveStylePresetAndStripsDirtyReferences() async throws {
        let capturedRequestBody = Mutex<Data?>(nil)
        let stagePNG = try makeSolidPNG(width: 512, height: 512, red: 90, green: 140, blue: 200)
        let stubHTTP = AuditStubHTTPClient { request in
            capturedRequestBody.withLock { $0 = request.httpBody }
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/x-zip-compressed"]
                )
            )
            // 返回空数据即可，我们仅校验已发出的请求体契约
            return (Data(), response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-test"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: stubHTTP)
        settings.load()

        let preset = StylePreset(
            name: "厚涂风格",
            positivePrompt: "impasto, painterly",
            negativePrompt: "flat color"
        )
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            stylePresetStore: .inMemory([preset])
        )
        model.selectModel(.v5Full)
        model.positivePrompt = "1girl, red scarf"
        model.negativePrompt = "blurry"
        model.activeStylePresetID = preset.id
        model.params.directorReferences = [DirectorReference(imageData: Data([0x01, 0x02]), kind: .character)]
        model.params.vibeReferences = [VibeReference(encodedData: Data([0x03]), strength: 0.6)]
        model.params.normalizeVibeStrength = true
        model.acceptProducedImages([GeneratedImage(data: stagePNG, index: 0)], usedParams: model.params)

        model.runEnhanceForSelectedImage(
            promptOverride: "1girl, red scarf",
            strength: 0.4,
            noise: 0.0,
            scaleOption: .original
        )

        // 等待后台任务发起网络请求
        for _ in 0..<50 {
            if capturedRequestBody.withLock({ $0 != nil }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let body = try #require(capturedRequestBody.withLock { $0 })
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let inputPrompt = try #require(json["input"] as? String)
        let paramsJSON = try #require(json["parameters"] as? [String: Any])
        let negativePrompt = try #require(paramsJSON["negative_prompt"] as? String)

        #expect(inputPrompt.contains("impasto"))
        #expect(negativePrompt.contains("flat color"))
        #expect(paramsJSON["director_reference_images"] == nil)
        #expect(paramsJSON["reference_image_multiple"] == nil)
        #expect(paramsJSON["normalize_reference_strength_multiple"] == nil)
    }

    @Test("P0-5 & P1-7：Focused Inpainting 上下文在载入新图与成图后清理，框外误涂回退整框蒙版，EXIF 旋转正确互换宽高")
    func focusedInpaintLifecycleOutOfBoxFallbackAndExifDimensions() async throws {
        let imageA = try makeSolidPNG(width: 512, height: 512, red: 220, green: 60, blue: 60)
        let imageB = try makeSolidPNG(width: 512, height: 512, red: 60, green: 180, blue: 220)

        let plan = FocusedInpaintProcessor.makePlan(
            sourceWidth: 512,
            sourceHeight: 512,
            normalizedSelection: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2),
            minContextRatio: 0.0
        )
        // P1-7：0% 上下文被钳制至至少 5%，保证回贴羽化空间
        #expect(plan.minContextRatio >= 0.05)

        // P1-7：仅在聚焦框外涂抹一笔时，不能生成全黑蒙版，应自动回退整框蒙版
        var outsideOnlyMask = InpaintMaskState()
        outsideOnlyMask.appendStroke(
            MaskStroke(points: [CGPoint(x: 0.05, y: 0.05)], normalizedLineWidth: 0.05)
        )
        let prepared = try #require(
            await FocusedInpaintProcessor.prepareCropAndMask(
                sourceImageData: imageA,
                maskState: outsideOnlyMask,
                plan: plan
            )
        )
        let maskCG = try #require(DataImageView.decodeCGImage(from: prepared.maskPNG))
        let centerWhite = try sampleGrayPixel(in: maskCG, x: maskCG.width / 2, y: maskCG.height / 2)
        #expect(centerWhite == 255)

        // P0-5：载入图库新图精修或成图落定后，activeFocusedInpaintContext 必须清空，避免重绘打开旧图
        let model = TestModelFactory.makeGenerateModel()
        model.commitInpaintSession(
            sourceImageData: imageA,
            maskState: outsideOnlyMask,
            strength: 0.75,
            preRenderedMaskPNG: prepared.maskPNG,
            preAlignedSourceData: prepared.croppedSourcePNG,
            focusedContext: FocusedInpaintContext(
                originalSourceData: imageA,
                plan: plan,
                maskPNGData: prepared.maskPNG
            )
        )
        #expect(model.activeFocusedInpaintContext != nil)

        model.loadExternalImageForRefine(data: imageB, format: .png, snapshot: nil, openRefineSheet: false)
        #expect(model.activeFocusedInpaintContext == nil)
        model.openInpaintSession()
        #expect(model.activeInpaintSession?.sourceImageData == imageB)

        // 成图完成后再次打开重绘同样面向新图
        model.activeFocusedInpaintContext = FocusedInpaintContext(
            originalSourceData: imageA,
            plan: plan,
            maskPNGData: prepared.maskPNG
        )
        model.acceptProducedImages([GeneratedImage(data: imageB, index: 0)], usedParams: model.params)
        #expect(model.activeFocusedInpaintContext == nil)

        // P1-7：EXIF 方向 6（右旋 90°）应互换物理宽高
        let rotatedJPEG = try makeRotatedJPEG(physicalWidth: 120, physicalHeight: 80, exifOrientation: 6)
        let dims = try #require(DataImageView.pixelDimensions(from: rotatedJPEG))
        #expect(dims.width == 80 && dims.height == 120)
    }

    @Test("P1-8：GalleryGenerationSnapshot 往返保留 autoTextRendering=false 与 v5FullMedium 精准参考升档模型")
    func gallerySnapshotPreservesAutoTextAndUpgradedV5Model() throws {
        var params = ImageGenerationParams(
            model: .v5FullMedium,
            prompt: "1girl, sign \"HELLO\"",
            negativePrompt: "lowres, extra fingers",
            directorReferences: [DirectorReference(imageData: Data([0x01]), kind: .character)],
            autoTextRendering: false
        )
        let snapshot = GalleryGenerationSnapshot(params: params)
        #expect(snapshot.model == .v5Full)
        #expect(snapshot.negativePrompt == "lowres, extra fingers")
        #expect(snapshot.autoTextRendering == false)

        let restored = snapshot.toImageGenerationParams(outputFormat: .png)
        #expect(restored.model == .v5Full)
        #expect(restored.autoTextRendering == false)

        // 导入不支持 Vibe 的 V5 元数据时不残留幽灵 vibeReferences
        params.vibeReferences = [VibeReference(encodedData: Data([0x01]), strength: 0.6)]
        let model = TestModelFactory.makeGenerateModel()
        let v5Metadata = NovelImageMetadata(
            source: .pngTextChunk,
            model: .v5Full,
            prompt: "1girl",
            vibeReferences: [VibeReference(encodedData: Data([0x01]), strength: 0.6)],
            normalizeVibeStrength: true
        )
        model.applyImportedMetadata(v5Metadata)
        #expect(model.params.vibeReferences.isEmpty)
        #expect(model.params.normalizeVibeStrength == false)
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
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func makeRotatedJPEG(physicalWidth: Int, physicalHeight: Int, exifOrientation: Int) throws -> Data {
        let ctx = try #require(
            CGContext(
                data: nil,
                width: physicalWidth,
                height: physicalHeight,
                bitsPerComponent: 8,
                bytesPerRow: physicalWidth * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: physicalWidth, height: physicalHeight))
        let image = try #require(ctx.makeImage())
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [kCGImagePropertyOrientation: exifOrientation]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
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
}

private nonisolated final class AuditStubHTTPClient: HTTPClient, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}
