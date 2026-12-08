import Foundation
import NovelCore
import Synchronization
import Testing

@testable import NovelNative

@MainActor
struct ReferenceAndCanvasModelTests {
    @Test("清空图生图上下文不误清风格参考，清空参考图不误清图生图底图")
    func keepsImg2ImgAndVibeStateIsolated() {
        let model = ReferenceAndCanvasModel(recipeImageFiles: InMemoryImageFileStore())
        let vibeData = Data([0x01, 0x02, 0x03])
        let sourceData = Data([0xAA, 0xBB])
        model.referenceDraft.vibeItems = [VibeSourceItem(sourceImageData: vibeData)]
        model.referenceDraft.img2imgSourceData = sourceData
        model.referenceDraft.img2imgMaskData = Data([0xCC])
        model.inpaintMaskState.appendStroke(
            MaskStroke(points: [CGPoint(x: 0.2, y: 0.2)], normalizedLineWidth: 0.1, isEraser: false)
        )

        model.clearImg2ImgAndInpaintContextOnly()
        #expect(model.referenceDraft.img2imgSourceData == nil)
        #expect(model.referenceDraft.img2imgMaskData == nil)
        #expect(!model.inpaintMaskState.hasPaintedRegion)
        #expect(model.activeFocusedInpaintContext == nil)
        #expect(model.referenceDraft.vibeItems.count == 1)

        model.referenceDraft.img2imgSourceData = sourceData
        model.clearReferenceItemsOnly()
        #expect(model.referenceDraft.vibeItems.isEmpty)
        #expect(model.referenceDraft.preciseItems.isEmpty)
        #expect(model.referenceDraft.img2imgSourceData == sourceData)
    }

    @Test("Vibe 编码命中内存 LRU 缓存并在收到内存警告后释放重算未缓存张数")
    func vibeEncodingCacheHitsAndClearsOnMemoryWarning() async throws {
        let model = ReferenceAndCanvasModel(recipeImageFiles: InMemoryImageFileStore())
        let sourceImage = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
        // 携带 focusSeed 以跳过预编码回填，专门验证内存 LRU 缓存本身命中与内存警告淘汰路径
        model.referenceDraft.vibeItems = [
            VibeSourceItem(
                sourceImageData: sourceImage,
                strength: 0.6,
                informationExtracted: 0.8,
                focusSeed: 42
            )
        ]

        let params = ImageGenerationParams(model: .v45Full, prompt: "1girl")
        #expect(
            model.uncachedVibeCountForAnlas(
                supportsVibeTransfer: true,
                baseParams: params,
                recipeAttachments: []
            ) == 1
        )

        let stubService = CountingEncodeVibeImageService()
        let first = try await model.resolveVibeReferencesIfNeeded(
            service: stubService,
            baseParams: params,
            recipeAttachments: [],
            onPersistRecipePreencoding: { _, _, _, _ in }
        )
        #expect(first.count == 1)
        #expect(stubService.encodeCallCount == 1)
        #expect(model.vibeCacheHitCount == 0)
        #expect(
            model.uncachedVibeCountForAnlas(
                supportsVibeTransfer: true,
                baseParams: params,
                recipeAttachments: []
            ) == 0
        )

        let second = try await model.resolveVibeReferencesIfNeeded(
            service: stubService,
            baseParams: params,
            recipeAttachments: [],
            onPersistRecipePreencoding: { _, _, _, _ in }
        )
        #expect(second.count == 1)
        #expect(stubService.encodeCallCount == 1)
        #expect(model.vibeCacheHitCount == 1)

        model.handleMemoryWarning()
        #expect(
            model.uncachedVibeCountForAnlas(
                supportsVibeTransfer: true,
                baseParams: params,
                recipeAttachments: []
            ) == 1
        )
    }
}

private nonisolated final class CountingEncodeVibeImageService: ImageService {
    private let countBox = Mutex(0)
    var encodeCallCount: Int {
        countBox.withLock { $0 }
    }

    var server: ServerProfile { .official }
    var supportsLivePreviewStream: Bool { false }

    func probeConnection() async throws(APIError) {}

    func generateImages(_ params: ImageGenerationParams) async throws(APIError) -> [GeneratedImage] {
        []
    }

    func generateImageStream(
        _ params: ImageGenerationParams
    ) async throws(APIError) -> AsyncThrowingStream<ImageStreamEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    func suggestTags(
        prompt: String,
        model: NovelImageModel,
        language: TagSuggestionLanguage
    ) async throws(APIError) -> [TagSuggestion] {
        []
    }

    func encodeVibe(_ request: EncodeVibeRequest) async throws(APIError) -> Data {
        countBox.withLock { $0 += 1 }
        return Data([0xDE, 0xAD, 0xBE, 0xEF])
    }

    func augmentImage(_ request: AugmentImageRequest) async throws(APIError) -> [GeneratedImage] {
        throw .invalidResponse
    }

    func upscaleImage(_ request: UpscaleRequest) async throws(APIError) -> [GeneratedImage] {
        throw .invalidResponse
    }
}
