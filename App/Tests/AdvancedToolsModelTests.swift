import CoreGraphics
import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct AdvancedToolsModelTests {
    @Test("多角色 5×5 网格站位代码与归一化坐标双向映射一致")
    func multiCharacterGridMapping() {
        let b3 = PromptCoordinates.grid(column: 1, row: 2)
        #expect(MultiCharacterDraft.gridCell(for: b3) == (1, 2))
        #expect(MultiCharacterDraft.positionCode(for: b3) == "B3")

        let d3 = PromptCoordinates.grid(column: 3, row: 2)
        #expect(MultiCharacterDraft.positionCode(for: d3) == "D3")

        var draft = MultiCharacterDraft(characters: [], autoPositions: false)
        draft.addCharacter()
        draft.assignGridPosition(column: 4, row: 0)
        #expect(MultiCharacterDraft.positionCode(for: draft.characters[0].center) == "E1")

        draft.autoPositions = true
        draft.assignGridPosition(column: 0, row: 4)
        #expect(MultiCharacterDraft.positionCode(for: draft.characters[0].center) == "E1")
    }

    @Test("重绘蒙版支持撤销、重做并导出同尺寸灰度 PNG")
    func inpaintMaskUndoRedoAndExport() throws {
        var mask = InpaintMaskState()
        #expect(!mask.canUndo)
        #expect(!mask.hasPaintedRegion)

        mask.appendStroke(
            MaskStroke(
                points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.50)],
                normalizedLineWidth: 0.12
            )
        )
        #expect(mask.canUndo)
        #expect(mask.hasPaintedRegion)

        mask.undo()
        #expect(!mask.hasPaintedRegion)
        #expect(mask.canRedo)

        mask.redo()
        #expect(mask.hasPaintedRegion)

        // 全覆盖橡皮擦后应准确识别为无有效涂抹区域
        mask.appendStroke(
            MaskStroke(
                points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.50)],
                normalizedLineWidth: 0.40,
                isEraser: true
            )
        )
        #expect(!mask.hasPaintedRegion)
        mask.undo()
        #expect(mask.hasPaintedRegion)

        let pngData = try #require(mask.renderMaskPNG(width: 256, height: 384))
        let dims = try #require(DataImageView.pixelDimensions(from: pngData))
        #expect(dims.width == 256)
        #expect(dims.height == 384)
    }

    @Test("相同源图、模型与信息提取度复用 Vibe 编码缓存")
    func vibeEncodingCacheReusesVector() async throws {
        actor CallCounter {
            var count = 0
            func increment() { count += 1 }
            func value() -> Int { count }
        }

        let counter = CallCounter()
        let http = AdvancedStubHTTPClient { request in
            await counter.increment()
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data([0xAA, 0xBB, 0xCC]), response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-vibe"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http)
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)

        let sampleImage = Data([0x01, 0x02, 0x03, 0x04])
        var draft = ReferenceDraft(mode: .vibe)
        draft.vibeItems = [VibeSourceItem(sourceImageData: sampleImage, strength: 0.6, informationExtracted: 1.0)]
        model.applyReferenceDraft(draft)

        let service = try settings.makeActiveImageService()
        let first = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        let second = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)

        #expect(first.count == 1)
        #expect(second == first)
        #expect(await counter.value() == 1)
        #expect(model.vibeCacheHitCount == 1)
    }

    @Test("激活含 Vibe 参考图的配方后走 encodeVibe 编码并命中缓存，且不污染手动参考图，手动参考图/图生图优先覆盖")
    func activeRecipeVibeEncodingAndPrecedence() async throws {
        actor RequestRecorder {
            var encodePaths: [String] = []
            var generateHasVibeRefs: [Bool] = []
            func recordEncode(_ path: String) { encodePaths.append(path) }
            func recordGenerate(hasVibe: Bool) { generateHasVibeRefs.append(hasVibe) }
            func encodeCount() -> Int { encodePaths.count }
            func generateVibeFlags() -> [Bool] { generateHasVibeRefs }
        }

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
        let recorder = RequestRecorder()
        let http = AdvancedStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let path = url.path()
            if path.localizedStandardContains("encode-vibe") {
                await recorder.recordEncode(path)
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (Data([0xDE, 0xAD, 0xBE, 0xEF]), response)
            }
            if path.localizedStandardContains("generate-image") {
                let bodyText = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                await recorder.recordGenerate(hasVibe: bodyText.localizedStandardContains("reference_image_multiple"))
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (fakePNG, response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
            )
            return (Data(), response)
        }

        let suiteName = "NovelNativeRecipeVibeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-vibe-recipe"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let recipeStore = InMemoryImageFileStore()
        let model = TestModelFactory.makeGenerateModel(settings: settings, recipeImageFiles: recipeStore)

        let vibeImage = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
        var draft = StylePresetDraft.newBlank()
        draft.name = "赛博 Vibe"
        draft.positivePrompt = "painterly"
        draft.vibeItems = [RecipeVibeDraftItem(imageData: vibeImage, strength: 0.65, informationExtracted: 0.9)]
        _ = try #require(model.saveStylePreset(draft: draft, activate: true))

        let service = try settings.makeActiveImageService()
        let first = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        let second = try await model.resolveVibeReferencesIfNeeded(service: service, baseParams: model.params)
        #expect(first.count == 1)
        #expect(first[0].strength == 0.65)
        #expect(first[0].informationExtracted == 0.9)
        #expect(second == first)
        #expect(await recorder.encodeCount() == 1)
        #expect(model.vibeCacheHitCount == 1)

        // 发起一次完整生图：命中已缓存的配方 Vibe，不污染手动 referenceDraft / params.vibeReferences
        model.startGeneration()
        for _ in 0..<60 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await recorder.generateVibeFlags() == [true])
        #expect(!model.hasActiveReferenceImages)
        #expect(model.params.vibeReferences.isEmpty)

        // 当用户启用了冲突的 img2img 时，不再附带配方 Vibe
        var img2imgDraft = ReferenceDraft(mode: .img2img)
        img2imgDraft.img2imgSourceData = Data([0x89, 0x50, 0x4E, 0x47, 0x09])
        model.applyReferenceDraft(img2imgDraft)
        #expect(model.effectiveVibeSourceItems(for: model.params).isEmpty)

        // 取消激活配方并清除 img2img 后，不再发送配方 Vibe
        model.clearImg2Img()
        model.clearStylePreset()
        model.positivePrompt = "1girl"
        model.startGeneration()
        for _ in 0..<60 {
            if await recorder.generateVibeFlags().count == 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(await recorder.generateVibeFlags() == [true, false])
    }

    @Test("相册保存闭包、分享临时文件导出与蒙版渲染在后台线程执行时不触发主线程隔离断言")
    func nonisolatedHelpersRunSafelyOffMainThread() async throws {
        let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let shareItem = GeneratedImageShareItem(data: samplePNG, format: .png)
        let exportedURL = try await GeneratedImageShareItem.writeTemporaryExportFile(for: shareItem)
        defer { try? FileManager.default.removeItem(at: exportedURL) }
        #expect(try Data(contentsOf: exportedURL) == samplePNG)

        let backgroundResult = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let changeBlock = PhotoLibrarySaver.makeAssetCreationBlock(for: samplePNG)
                _ = changeBlock

                var mask = InpaintMaskState()
                mask.appendStroke(
                    MaskStroke(
                        points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.8, y: 0.8)],
                        normalizedLineWidth: 0.1
                    )
                )
                let rendered = mask.renderMaskPNG(width: 128, height: 128)
                continuation.resume(returning: rendered != nil)
            }
        }
        #expect(backgroundResult)
    }
}

private struct AdvancedStubHTTPClient: HTTPClient {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}
