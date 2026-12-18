import Foundation
import ImageIO
import NovelCore
import Synchronization
import Testing
import UIKit

@testable import NovelNative

@MainActor
struct GenerateModelTests {
    @Test("提示词辅助函数正确提取末尾词节、识别日英语言并按 V4.5+ 数值权重步进")
    func promptTagHelperTransformations() {
        #expect(PromptTagHelper.currentTrailingFragment(in: "1girl, {silver hair}, blue_ar") == "blue_ar")
        #expect(PromptTagHelper.detectLanguage(for: "blue_ar") == .en)
        #expect(PromptTagHelper.detectLanguage(for: "銀髪") == .jp)
        #expect(PromptTagHelper.detectLanguage(for: "あおぞら") == .jp)

        let replaced = PromptTagHelper.replacingTrailingFragment(
            in: "1girl, silver hair, blue_ar",
            with: "blue archive"
        )
        #expect(replaced == "1girl, silver hair, blue archive, ")

        let strengthened = PromptTagHelper.adjustingTrailingTokenWeight(
            in: "1girl, masterpiece",
            strengthen: true
        )
        #expect(strengthened == "1girl, 1.1::masterpiece::")

        let unwrapped = PromptTagHelper.adjustingTrailingTokenWeight(
            in: strengthened,
            strengthen: false
        )
        #expect(unwrapped == "1girl, masterpiece")

        let weakened = PromptTagHelper.adjustingTrailingTokenWeight(
            in: unwrapped,
            strengthen: false
        )
        #expect(weakened == "1girl, 0.9::masterpiece::")

        #expect(PromptTagHelper.adjustingTrailingTokenWeight(in: "   ", strengthen: true) == "   ")
    }

    @Test("标签视图的文本替换、增强、重置与删除只改当前分段的提示词，V4.5/V5 统一使用数值权重")
    func promptTagEditingFollowsModelStyle() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "1girl, silver hair"
        model.negativePrompt = "blurry"
        model.activePromptSegment = .positive

        model.selectedModel = .v45Full
        model.adjustActivePromptTag(at: 1, step: 1)
        #expect(model.positivePrompt == "1girl, 1.1::silver hair::")
        #expect(model.negativePrompt == "blurry")

        model.replaceActivePromptTagText(at: 1, with: "long silver hair")
        #expect(model.positivePrompt == "1girl, 1.1::long silver hair::")
        #expect(model.negativePrompt == "blurry")

        model.resetActivePromptTagWeight(at: 1)
        #expect(model.positivePrompt == "1girl, long silver hair")

        model.replaceActivePromptTagText(at: 1, with: "  ")
        #expect(model.positivePrompt == "1girl")

        model.positivePrompt = "1girl, silver hair"
        model.selectedModel = .v5Full
        model.adjustActivePromptTag(at: 1, step: 1)
        #expect(model.positivePrompt == "1girl, 1.1::silver hair::")

        model.removeActivePromptTag(at: 0)
        #expect(model.positivePrompt == "1.1::silver hair::")
    }

    @Test("应用画师联想候选时自动写入 artist:<name> 且不重复前缀")
    func applyingArtistSuggestionInsertsNormalizedPrefix() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "1girl, wlo"
        model.activePromptSegment = .positive
        model.promptEditorMode = .text

        let plainArtist = TagSuggestion(
            tag: "wlop",
            englishTag: "wlop",
            count: 24_000,
            category: .artist,
            source: .localCatalog
        )
        model.applyTagSuggestion(plainArtist)
        #expect(model.positivePrompt == "1girl, artist:wlop, ")

        model.positivePrompt = "1girl, artist:cilo"
        let prefixedArtist = TagSuggestion(
            tag: "artist:ciloranko",
            englishTag: "artist:ciloranko",
            count: 18_500,
            category: .artist,
            source: .localCatalog
        )
        model.applyTagSuggestion(prefixedArtist)
        #expect(model.positivePrompt == "1girl, artist:ciloranko, ")
    }

    @Test("标签视图新增词条：草稿追加为新词条，空草稿不改动，联想词同样追加")
    func tagDraftCommit() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "1girl, silver hair, "
        model.promptEditorMode = .tags

        model.tagDraft = "blue eyes"
        #expect(model.tagDraftContext == "1girl, silver hair, blue eyes")
        model.tagDraft = "  blue eyes "
        model.commitTagDraft()
        #expect(model.positivePrompt == "1girl, silver hair, blue eyes, ")
        #expect(model.tagDraft.isEmpty)

        model.commitTagDraft()
        #expect(model.positivePrompt == "1girl, silver hair, blue eyes, ")

        model.commitTagDraft("smile")
        #expect(model.positivePrompt == "1girl, silver hair, blue eyes, smile, ")
        #expect(
            PromptTagParser.parse(model.positivePrompt).map(\.text) == ["1girl", "silver hair", "blue eyes", "smile"])
    }

    @Test("切换分段前并入草稿：草稿进入原分段，不污染另一分段")
    func tagDraftStaysInOriginalSegment() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "1girl"
        model.negativePrompt = "blurry"
        model.promptEditorMode = .tags
        model.tagDraft = "smile"

        model.commitTagDraft()
        model.activePromptSegment = .negative

        #expect(model.positivePrompt == "1girl, smile, ")
        #expect(model.negativePrompt == "blurry")
        #expect(model.tagDraft.isEmpty)
    }

    @Test("参数重置保留用户提示词并恢复默认采样设置")
    func resetParametersPreservesPrompts() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "1girl, floating petals"
        model.params.negativePrompt = "blurry"
        model.params.steps = 45
        model.params.scale = 8.0
        model.params.resolution = .largeLandscape

        model.resetParameters()

        #expect(model.params.prompt == "1girl, floating petals")
        #expect(model.params.negativePrompt == "blurry")
        #expect(model.params.steps == 28)
        #expect(model.params.scale == 5.0)
        #expect(model.params.resolution == .normalPortrait)
    }

    @Test("缺少 Token 时触发引导回调并给出简短提示")
    func missingTokenTriggersOnboarding() {
        let settings = TestModelFactory.makeSettingsModel()
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        var didRequestOnboarding = false
        model.onRequireOnboarding = { didRequestOnboarding = true }

        model.startGeneration()

        #expect(didRequestOnboarding)
        #expect(model.phase == .idle)
        #expect(model.errorMessage != nil)
    }

    @Test("普通生图成功后进入 completed 阶段并通知图库入库回调")
    func nonStreamingGenerationCompletes() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let status = url.path().contains("subscription") ? 404 : 200
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "1girl, sunlight"

        var capturedCount = 0
        model.onImagesProduced = { images, _ in
            capturedCount = images.count
        }

        model.startGeneration()
        for _ in 0..<40 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(capturedCount == 1)
        #expect(model.phase.selectedImage?.data == fakePNG)
    }

    @Test("画幅比例与尺寸档位切换正确组合预设，且支持壁纸与张数边界夹紧")
    func aspectRatioAndSizeTierSelection() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)

        model.selectAspectRatio(.landscape)
        #expect(model.params.resolution == .normalLandscape)
        #expect(model.activeAspectRatio == .landscape)
        #expect(model.activeSizeTier == .normal)

        model.selectSizeTier(.large)
        #expect(model.params.resolution == .largeLandscape)

        model.selectAspectRatio(.square)
        #expect(model.params.resolution == .largeSquare)

        model.selectAspectRatio(.wallpaperPortrait)
        #expect(model.params.resolution == .wallpaperPortrait)
        #expect(model.activeSizeTier == nil)

        model.selectSizeTier(.small)
        #expect(model.params.resolution == .smallPortrait)

        model.selectSampleCount(8)
        #expect(model.params.sampleCount == 4)
        model.selectSampleCount(0)
        #expect(model.params.sampleCount == 1)
    }

    @Test("画幅主序、极简胶囊文案与高级采样参数偏离检测符合统一规范")
    func aspectOrderPillLabelsAndCustomSamplingDetection() {
        #expect(GenerateAspectRatio.primaryCases == [.portrait, .square, .landscape])
        #expect(ReferenceDraft().mode == .vibe)

        #expect(NovelParameterLabels.resolutionPillLabel(.normalPortrait) == "2:3")
        #expect(NovelParameterLabels.resolutionPillLabel(.normalSquare) == "1:1")
        #expect(NovelParameterLabels.resolutionPillLabel(.wallpaperPortrait) == "9:16")
        #expect(NovelParameterLabels.resolutionPillLabel(.largePortrait) == "2:3 · \(String(localized: "大"))")
        #expect(NovelParameterLabels.resolutionPillLabel(.smallLandscape) == "3:2 · \(String(localized: "小"))")
        #expect(NovelParameterLabels.resolutionPillLabel(.custom(width: 1024, height: 768)) == "1024×768")

        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        #expect(!model.hasCustomSamplingParameters)

        model.params.scale = 6.5
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)

        model.params.steps = 36
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)

        model.params.sampler = .dpmpp2M
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)

        model.params.noiseSchedule = .native
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)

        model.params.dynamicThresholding = true
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)

        model.params.skipCfgAboveSigma = 19.0
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)

        model.selectModel(.v5Full)
        #expect(!model.hasCustomSamplingParameters)
        model.isMediumEffort = true
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)

        model.params.sampleCount = 3
        #expect(model.hasCustomSamplingParameters)
        model.resetParameters()
        #expect(!model.hasCustomSamplingParameters)
    }

    @Test("悬浮附件状态统计非随机种子、参考图、以图生图与多角色，不包含负向提示词且支持一键清除")
    func floatingAttachmentStateExcludesNegativePrompt() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)

        model.params.negativePrompt = "lowres, bad anatomy"
        #expect(!model.hasAnyFloatingAttachment)

        model.applyManualSeed(12_345, mode: .locked)
        #expect(model.hasAnyFloatingAttachment)
        model.setSeedModeRandom()
        #expect(!model.hasAnyFloatingAttachment)

        model.openCustomResolutionParameters()
        #expect(model.activeSheet == .customResolution)
        if case .custom(let width, let height) = model.params.resolution {
            #expect(width == 832 && height == 1216)
        } else {
            Issue.record("openCustomResolutionParameters 应将分辨率切换为当前尺寸的 custom 档")
        }

        let sample = Data([0x01, 0x02, 0x03])
        var draft = ReferenceDraft(mode: .vibe)
        draft.vibeItems = [VibeSourceItem(sourceImageData: sample, strength: 0.6, informationExtracted: 1.0)]
        model.applyReferenceDraft(draft)
        model.params.characterPrompts = [CharacterPrompt(prompt: "1girl")]

        #expect(model.hasAnyFloatingAttachment)
        #expect(model.activeReferenceCount == 1)
        #expect(model.activeCharacterCount == 1)

        model.clearReferenceImages()
        #expect(!model.hasActiveReferenceImages)
        #expect(model.hasAnyFloatingAttachment)

        model.clearCharacters()
        #expect(!model.hasAnyFloatingAttachment)
        #expect(model.params.negativePrompt == "lowres, bad anatomy")
    }

    @Test("点数不足错误标记独立状态，重试前清除错误")
    func insufficientCreditsErrorTracking() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)

        model.reportAPIError(.insufficientCredits(message: nil))
        #expect(model.lastErrorWasInsufficientCredits)
        #expect(model.errorMessage != nil)

        model.dismissError()
        #expect(!model.lastErrorWasInsufficientCredits)
        #expect(model.errorMessage == nil)
    }

    @Test("NovelAI 提示词按类别分类整理，统一标点、去重、转空格并保留数值权重块与颜文字")
    func formatNovelAIPromptPreservesSyntax() {
        let messy =
            "{masterpiece}，artist:wlop、 1.2::neon_signs,  rain::\n\n1girl，silver_hair,  Silver Hair ,  @_@ , o_o , {} , [blurry] ; "
        let formatted = PromptTagHelper.formatPrompt(messy)
        #expect(
            formatted
                == "artist:wlop, 1girl, silver hair, @_@, o_o, [blurry], 1.2::neon signs, rain::, {masterpiece}"
        )

        let extractedStyle = PromptTagHelper.extractStyleTags(from: formatted)
        #expect(extractedStyle == "artist:wlop, {masterpiece}")

        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "masterpiece, 1girl，  silver_hair, 1girl"
        #expect(model.formatActivePrompt())
        #expect(model.params.prompt == "1girl, silver hair, masterpiece")
        #expect(!model.formatActivePrompt())
    }

    @Test("画风预设仅合并提示词，不触发以图生图或参考图字段")
    func stylePresetMergesPromptsWithoutReferences() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        let preset = StylePreset(
            name: "厚涂夜景",
            positivePrompt: "artist:wlop, painterly, masterpiece",
            negativePrompt: "lowres, flat colors"
        )
        model.saveStylePreset(preset, activate: true)
        model.params.prompt = "1girl, silver hair, masterpiece"
        model.params.negativePrompt = "blurry"

        let resolved = model.resolvedParamsForGeneration()
        #expect(resolved.prompt == "artist:wlop, painterly, 1girl, silver hair, masterpiece")
        #expect(resolved.negativePrompt == "blurry, lowres, flat colors")
        #expect(resolved.img2img == nil)
        #expect(resolved.vibeReferences.isEmpty)
        #expect(resolved.directorReferences.isEmpty)
        #expect(model.activeStylePreset?.id == preset.id)
        #expect(model.hasAnyFloatingAttachment)

        model.clearStylePreset()
        #expect(model.activeStylePreset == nil)
        #expect(!model.hasAnyFloatingAttachment)
    }

    @Test("生成页新建配方自动承接当前正负向提示词、Vibe 参考图与成图封面，并支持一键仅筛画风词")
    func stylePresetDraftFromCurrentGenerationContext() {
        let model = TestModelFactory.makeGenerateModel()
        model.positivePrompt = "1girl, silver hair, artist:wlop, painterly, masterpiece"
        model.negativePrompt = "lowres, bad anatomy"

        let vibeBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02])
        var refDraft = ReferenceDraft(mode: .vibe)
        refDraft.vibeItems = [
            VibeSourceItem(
                sourceImageData: vibeBytes,
                thumbnailData: nil,
                displayName: "冷色参考",
                strength: 0.72,
                informationExtracted: 0.85
            )
        ]
        model.applyReferenceDraft(refDraft)

        let stageBytes = Data([0x89, 0x50, 0x4E, 0x47, 0xAA, 0xBB, 0xCC])
        model.acceptProducedImages(
            [GeneratedImage(data: stageBytes, index: 0, seed: 123_456, format: .png)],
            usedParams: model.params
        )

        var draft = StylePresetDraft.fromCurrentGeneration(model: model)
        #expect(draft.activateAfterSave)
        #expect(!draft.isEditingExisting)
        // 已挂载 Vibe 风格参考图时，默认不自动混入显式画师词，画师词仍保留在挑词芯片区供显式勾选
        #expect(draft.positivePrompt == "1girl, silver hair, painterly, masterpiece")
        #expect(draft.negativePrompt == "lowres, bad anatomy")
        #expect(draft.sourceTags == ["1girl", "silver hair", "artist:wlop", "painterly", "masterpiece"])
        #expect(draft.selectedSourceTags.count == 4)
        #expect(!draft.selectedSourceTags.contains("artist:wlop"))

        let optInDraft = StylePresetDraft.fromCurrentGeneration(model: model, includeArtistTagsWhenHasVibe: true)
        #expect(optInDraft.positivePrompt == "1girl, silver hair, artist:wlop, painterly, masterpiece")
        #expect(optInDraft.selectedSourceTags.count == 5)
        #expect(draft.coverImageData == stageBytes)
        #expect(draft.vibeItems.count == 1)
        #expect(draft.vibeItems.first?.imageData == vibeBytes)
        #expect(draft.vibeItems.first?.displayName == "冷色参考")
        #expect(abs((draft.vibeItems.first?.strength ?? 0) - 0.72) < 0.001)
        #expect(abs((draft.vibeItems.first?.informationExtracted ?? 0) - 0.85) < 0.001)

        // 用户点击「仅画风」后自动过滤掉人物与外貌词，仅保留画师/画风/质量标签
        draft.selectHeuristicStyleTags()
        #expect(draft.positivePrompt == "artist:wlop, painterly, masterpiece")

        // 无成图时自动回退取参考图作为封面；完全空白时等同空白新建
        let emptyModel = TestModelFactory.makeGenerateModel()
        let emptyDraft = StylePresetDraft.fromCurrentGeneration(model: emptyModel)
        #expect(emptyDraft.positivePrompt.isEmpty)
        #expect(emptyDraft.negativePrompt.isEmpty)
        #expect(emptyDraft.sourceTags.isEmpty)
        #expect(emptyDraft.vibeItems.isEmpty)
        #expect(emptyDraft.coverImageData == nil)
    }

    @Test("从图库存画风预设支持按标签胶囊点选与精准还原快照画风串")
    func stylePresetDraftChipSelectionAndSnapshotRecall() {
        let record = GalleryRecord(
            fileName: "sample.png",
            formatRawValue: "png",
            width: 832,
            height: 1216,
            modelIdentifier: "nai-diffusion-4-5-full",
            prompt: "1girl, silver hair, ciloranko, rella, painterly, masterpiece",
            negativePrompt: "lowres",
            snapshotData: Data()
        )

        var draft = StylePresetDraft.fromGalleryRecord(record)
        #expect(draft.sourceTags == ["1girl", "silver hair", "ciloranko", "rella", "painterly", "masterpiece"])
        #expect(draft.selectedSourceTags == ["painterly", "masterpiece"])

        draft.toggleSourceTag("ciloranko")
        draft.toggleSourceTag("rella")
        #expect(draft.positivePrompt == "ciloranko, rella, painterly, masterpiece")

        let snapshot = GalleryGenerationSnapshot(
            params: ImageGenerationParams(model: .v45Full, prompt: record.prompt),
            stylePresetPrompt: "ciloranko, rella"
        )
        let recalled = StylePresetDraft.fromGalleryRecord(record, snapshot: snapshot)
        #expect(recalled.selectedSourceTags == ["ciloranko", "rella"])
        #expect(recalled.positivePrompt == "ciloranko, rella")
    }

    @Test("多图全屏预览关闭后按 onDismiss 安全衔接精修与重绘，且不冲突")
    func lightboxPostDismissActionHandoff() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        let img1 = GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47, 0x01]), index: 0, format: .png)
        let img2 = GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47, 0x02]), index: 1, format: .png)
        model.acceptProducedImages([img1, img2], usedParams: model.params)

        model.isLightboxPresented = true
        model.selectCompletedImage(at: 1)
        model.requestPostLightboxAction(.openRefine)
        #expect(!model.isLightboxPresented)
        #expect(model.activeSheet == nil)

        model.performPendingPostLightboxAction()
        #expect(model.activeSheet == .refine)
        #expect(model.pendingPostLightboxAction == nil)

        model.activeSheet = nil
        model.isLightboxPresented = true
        model.requestPostLightboxAction(.openInpaint)
        #expect(!model.isLightboxPresented)
        #expect(!model.isInpaintPresented)

        model.performPendingPostLightboxAction()
        #expect(model.isInpaintPresented)
    }

    @Test("局部重绘无源图时不弹出空白全屏覆盖层，提交蒙版清空互斥参考并同步分辨率，全擦除清空源图")
    func inpaintSessionGuardMutualExclusionAndResolutionSync() throws {
        let model = TestModelFactory.makeGenerateModel()
        // 无源图时绝不弹出空白 fullScreenCover
        model.openInpaintSession()
        #expect(!model.isInpaintPresented)

        // 构造 1024x1024 真实 PNG 源图（显式 scale=1，与当前 normalPortrait 832x1216 不同）
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 1024), format: format)
        let squarePNG = try #require(
            renderer.image { ctx in
                UIColor.systemTeal.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
            }.pngData()
        )
        let img = GeneratedImage(data: squarePNG, index: 0, format: .png)
        model.acceptProducedImages([img], usedParams: model.params)
        // 预先挂载互斥的 Vibe 与角色参考
        model.params.vibeReferences = [VibeReference(encodedData: Data([0x01, 0x02]), strength: 0.6)]
        model.params.directorReferences = [DirectorReference(imageData: squarePNG, kind: .character)]
        model.referenceDraft.vibeItems = [VibeSourceItem(sourceImageData: squarePNG)]
        model.referenceDraft.characterSourceData = squarePNG

        model.openInpaintSession()
        #expect(model.isInpaintPresented)

        var paintedMask = InpaintMaskState()
        paintedMask.appendStroke(
            MaskStroke(
                points: [CGPoint(x: 0.25, y: 0.25), CGPoint(x: 0.75, y: 0.75)],
                normalizedLineWidth: 0.1,
                isEraser: false
            )
        )
        model.commitInpaintSession(sourceImageData: squarePNG, maskState: paintedMask, strength: 0.85)

        // 必须清空互斥的 Vibe，但保留精准参考以支持 V4.5 Reference Inpainting，并将分辨率同步为 1024x1024
        #expect(model.params.vibeReferences.isEmpty)
        #expect(model.params.directorReferences.count == 1)
        #expect(model.referenceDraft.vibeItems.isEmpty)
        #expect(model.referenceDraft.preciseItems.count == 1)
        #expect(model.params.resolution == .normalSquare)
        #expect(model.params.img2img?.maskData != nil)
        #expect(model.referenceDraft.img2imgSourceData == squarePNG)

        // 擦空全部蒙版后提交：同步清理 img2img 与 img2imgSourceData
        model.commitInpaintSession(sourceImageData: squarePNG, maskState: InpaintMaskState(), strength: 0.7)
        #expect(model.params.img2img == nil)
        #expect(model.referenceDraft.img2imgSourceData == nil)
        #expect(model.referenceDraft.img2imgMaskData == nil)
    }

    @Test("词边界分类不误把 pink hair / winking 判成画风词，且合并预设不破坏自然语言原文")
    func promptClassificationWordBoundaryAndNonDestructiveMerge() {
        #expect(PromptTagHelper.classifyTag("pink hair") == .character)
        #expect(PromptTagHelper.classifyTag("winking") == .other)
        #expect(PromptTagHelper.classifyTag("ink wash") == .style)

        let merged = PromptTagHelper.mergePrompts(
            "A girl with pink hair standing under neon rain.",
            with: "artist:wlop, painterly"
        )
        #expect(merged == "artist:wlop, painterly, A girl with pink hair standing under neon rain.")
    }

    @Test("无网络环境下支持中文反查本地词库，选中后自动触发逗号后的共现下一词预测")
    func offlineChineseSearchAndChainedCooccurrencePrediction() async throws {
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: true)
        let settings = TestModelFactory.makeSettingsModel(
            http: OfflineHTTPClient(),
            cooccurrencePack: pack
        )
        settings.load()
        await settings.catalogPacks.refreshCooccurrenceStatus()

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            cooccurrencePack: pack
        )

        model.activePromptText = "水手服"
        model.scheduleTagSuggestions(for: model.activePromptText, debounceMilliseconds: 0)
        for _ in 0..<40 {
            if !model.tagSuggestions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let first = try #require(model.tagSuggestions.first)
        #expect(first.tag == "serafuku")
        #expect(first.localizedTranslation == "水手服")
        #expect(first.source == .localCatalog)

        // 选中后末尾追加 ", "，自动串联触发共现预测
        model.applyTagSuggestion(first)
        #expect(model.activePromptText == "serafuku, ")
        for _ in 0..<40 {
            if model.tagSuggestions.contains(where: { $0.source == .cooccurrencePrediction }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.tagSuggestions.first?.tag == "sailor collar")
        #expect(model.tagSuggestions.first?.localizedTranslation == "水手领")
        #expect(model.tagSuggestions.first?.source == .cooccurrencePrediction)
    }

    @Test("未安装共现预测包时在逗号后展示下载入口，负向提示词不展示")
    func cooccurrenceDownloadOfferVisibility() async {
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        let settings = TestModelFactory.makeSettingsModel(cooccurrencePack: pack)
        await settings.catalogPacks.refreshCooccurrenceStatus()

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            cooccurrencePack: pack
        )
        model.activePromptText = "1girl, "
        #expect(model.showsCooccurrenceDownloadOffer)

        model.activePromptSegment = .negative
        model.activePromptText = "lowres, "
        #expect(!model.showsCooccurrenceDownloadOffer)
    }

    @Test("提示词拆分为独立观察属性后与 params 读写保持双向一致且支持编辑态切换")
    func decoupledPromptPropertiesStaySyncedWithParams() {
        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)

        #expect(!model.isPromptEditing)
        #expect(!model.isPositivePromptNonEmpty)

        model.isPromptEditing = true
        model.activePromptText = "1girl, silver hair"
        #expect(model.isPositivePromptNonEmpty)
        #expect(model.params.prompt == "1girl, silver hair")

        model.activePromptSegment = .negative
        model.activePromptText = "lowres"
        #expect(model.isNegativePromptNonEmpty)
        #expect(model.params.negativePrompt == "lowres")

        model.params = ImageGenerationParams(model: .v5Full, prompt: "forest", negativePrompt: "blurry")
        #expect(model.selectedModel == .v5Full)
        #expect(model.positivePrompt == "forest")
        #expect(model.negativePrompt == "blurry")
    }

    @Test("第三方中转站模式下同样支持 artist: 前缀检索与 Danbooru 公开在线补全兜底")
    func relayServerSupportsArtistPrefixAndDanbooruOnlineFallback() async throws {
        let servers = InMemoryServerProfileStore()
        let relay = try ServerProfile.custom(
            name: "中转站",
            baseURLString: "https://relay.example.com/nai"
        )
        try servers.saveCustomProfiles([relay])
        servers.setSelectedServerID(relay.id)

        let settings = TestModelFactory.makeSettingsModel(
            credentials: InMemoryCredentialStore(tokens: [relay.id: "sk-relay"]),
            servers: servers,
            cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        )
        settings.load()
        #expect(!settings.isOfficialSelected)
        #expect(settings.catalogPacks.danbooruAutocompleteEnabled)

        let stubOnline = GenerateStubDanbooruOnlineSource(
            searchResults: [
                TagSuggestion(
                    tag: "artist:new_danbooru_artist",
                    englishTag: "artist:new_danbooru_artist",
                    count: 500,
                    category: .artist,
                    source: .remoteDanbooru
                )
            ]
        )

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: false),
            danbooruOnline: stubOnline
        )

        model.activePromptText = "artist:wl"
        model.scheduleTagSuggestions(for: model.activePromptText, debounceMilliseconds: 0)
        for _ in 0..<40 {
            if model.tagSuggestions.contains(where: { $0.source == .remoteDanbooru }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.tagSuggestions.first?.tag == "artist:wlop")
        #expect(model.tagSuggestions.contains { $0.tag == "artist:new_danbooru_artist" })
    }

    @Test("生图全流程自动申请并释放后台保活守卫，且完成后清理待恢复元数据")
    func backgroundGuardAcquiresAndReleasesOnGeneration() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let status = url.path().localizedStandardContains("subscription") ? 404 : 200
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appending(
            path: "GenerateModelTests-BG-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let recoveryStore = PendingGenerationRecoveryStore(directoryURL: tempDir)

        let recorder = BackgroundGuardRecorder()
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            backgroundGuard: recorder.makeGuard(),
            recoveryStore: recoveryStore
        )
        model.params.prompt = "1girl, twilight"

        model.startGeneration()
        #expect(recorder.beganNames == ["NovelNative.GenerateImage"])
        #expect(recorder.guardInstance?.isActive == true)

        for _ in 0..<60 {
            if case .completed = model.phase, !recorder.endedIDs.isEmpty { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(recorder.endedIDs == [UIBackgroundTaskIdentifier(rawValue: 1)])
        #expect(recorder.guardInstance?.isActive == false)
        #expect(model.phase.selectedImage?.data == fakePNG)
        #expect(recoveryStore.loadAll().isEmpty)
    }

    @Test("后台保活到期回调仅释放后台任务句柄，绝不取消正在进行的生图任务")
    func backgroundGuardExpirationDoesNotCancelActiveGeneration() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
        let gate = AsyncRequestGate()
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            try await gate.waitForRelease()
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appending(
            path: "GenerateModelTests-Expire-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let recoveryStore = PendingGenerationRecoveryStore(directoryURL: tempDir)

        let recorder = BackgroundGuardRecorder()
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            backgroundGuard: recorder.makeGuard(),
            recoveryStore: recoveryStore
        )
        model.params.prompt = "1girl, nebula"

        var producedCount = 0
        model.onImagesProduced = { images, _ in
            producedCount = images.count
        }

        model.startGeneration()
        for _ in 0..<60 {
            if gate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(gate.hasEntered)
        #expect(model.phase.isGenerating)
        #expect(recorder.guardInstance?.isActive == true)
        #expect(recorder.endedIDs.isEmpty)

        // 模拟 ~30 秒保活到期：仅结束后台句柄，绝不取消生图 Task
        recorder.fireLatestExpiration()
        #expect(recorder.guardInstance?.isActive == false)
        #expect(recorder.endedIDs == [UIBackgroundTaskIdentifier(rawValue: 1)])
        #expect(model.phase.isGenerating)

        // 服务端在到期后完成返回，生图任务仍应顺利产出成图且不重复 endBackgroundTask
        gate.release()
        for _ in 0..<60 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(producedCount == 1)
        #expect(model.phase.selectedImage?.data == fakePNG)
        #expect(recorder.endedIDs.count == 1)
        #expect(recoveryStore.loadAll().isEmpty)
    }

    @Test("手动停止生图立即释放后台保活守卫、清理恢复元数据并终止请求")
    func stopGenerationImmediatelyReleasesBackgroundGuard() async throws {
        let gate = AsyncRequestGate()
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            try await gate.waitForRelease()
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(), response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appending(
            path: "GenerateModelTests-Stop-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let recoveryStore = PendingGenerationRecoveryStore(directoryURL: tempDir)

        let recorder = BackgroundGuardRecorder()
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            backgroundGuard: recorder.makeGuard(),
            recoveryStore: recoveryStore
        )
        model.params.prompt = "1girl, rain"

        model.startGeneration()
        for _ in 0..<60 {
            if gate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(recorder.guardInstance?.isActive == true)

        model.stopGeneration()
        #expect(model.phase == .idle)
        #expect(recorder.guardInstance?.isActive == false)
        #expect(recorder.endedIDs == [UIBackgroundTaskIdentifier(rawValue: 1)])
        #expect(recoveryStore.loadAll().isEmpty)
        gate.release()
    }

    @Test("放大与精修工具同样申请并释放后台保活守卫")
    func upscaleAndDirectorToolUseBackgroundGuard() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x02])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let status = url.path().localizedStandardContains("subscription") ? 404 : 200
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory.appending(
            path: "GenerateModelTests-Tools-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let recoveryStore = PendingGenerationRecoveryStore(directoryURL: tempDir)

        let recorder = BackgroundGuardRecorder()
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            backgroundGuard: recorder.makeGuard(),
            recoveryStore: recoveryStore
        )
        model.acceptProducedImages(
            [GeneratedImage(data: fakePNG, index: 0, format: .png)],
            usedParams: model.params
        )

        model.upscaleSelectedImage()
        for _ in 0..<60 {
            if !model.phase.isGenerating, recorder.endedIDs.count == 1 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(recorder.beganNames == ["NovelNative.UpscaleImage"])
        #expect(recorder.endedIDs.count == 1)

        model.runDirectorTool(kind: .lineart, emotion: .happy, colorizePrompt: "", defry: 0)
        for _ in 0..<60 {
            if !model.phase.isGenerating, recorder.endedIDs.count == 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(recorder.beganNames == ["NovelNative.UpscaleImage", "NovelNative.DirectorTool"])
        #expect(recorder.endedIDs.count == 2)
        #expect(recoveryStore.loadAll().isEmpty)
    }

    @Test("App 重启后收到孤立后台响应时自动解码成图并补录至图库、清理恢复元数据")
    func appModelRecoversOrphanBackgroundResponseIntoGallery() async throws {
        let samplePNGBase64 =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="
        let tempDir = FileManager.default.temporaryDirectory.appending(
            path: "GenerateModelTests-Orphan-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let recoveryStore = PendingGenerationRecoveryStore(directoryURL: tempDir)

        let metadata = PendingGenerationMetadata(
            taskID: "orphan-task-1",
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl, starry sky"),
            stylePresetPrompt: "painterly",
            isStreaming: true
        )
        try recoveryStore.save(metadata)

        let appModel = AppModel(dependencies: .preview(), recoveryStore: recoveryStore)
        #expect(appModel.gallery.records.isEmpty)

        let ssePayload = Data(
            """
            event: newImage
            data: {"event_type":"intermediate","samp_ix":0,"step_ix":4,"gen_id":"g1","image":"\(samplePNGBase64)"}

            event: newImage
            data: {"event_type":"final","samp_ix":0,"step_ix":28,"gen_id":"g1","image":"\(samplePNGBase64)"}

            """.utf8
        )
        let response = try #require(
            HTTPURLResponse(
                url: ServerProfile.official.baseURL.appending(path: "ai/generate-image-stream"),
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )
        )

        await appModel.handleRecoveredBackgroundResponse(
            taskID: "orphan-task-1",
            responseData: ssePayload,
            response: response
        )

        #expect(appModel.gallery.records.count == 1)
        #expect(appModel.gallery.records.first?.prompt == "1girl, starry sky")
        #expect(recoveryStore.load(taskID: "orphan-task-1") == nil)
    }

    @Test("后台恢复支持按 serverID 同源鉴权、异源剥离鉴权拉取外链图，并等待磁盘入库后清理元数据")
    func recoveredBackgroundResponseSupportsRemoteURLsAndAwaitsDiskIngest() async throws {
        let samplePNGBase64 =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="
        let tempDir = FileManager.default.temporaryDirectory.appending(
            path: "NovelNativeRemoteRecoveryTest-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        let galleryDir = FileManager.default.temporaryDirectory.appending(
            path: "NovelNativeRemoteRecoveryGallery-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            try? FileManager.default.removeItem(at: galleryDir)
        }
        let recoveryStore = PendingGenerationRecoveryStore(directoryURL: tempDir)
        let relayProfile = try ServerProfile.custom(
            name: "Relay",
            baseURLString: "https://relay.example.com/v1"
        )
        let servers = InMemoryServerProfileStore()
        try servers.saveCustomProfiles([relayProfile])
        servers.setSelectedServerID(relayProfile.id)
        let credentials = InMemoryCredentialStore()
        try credentials.setToken("relay-secret-token", for: relayProfile.id)

        let pngBytes = try #require(Data(base64Encoded: samplePNGBase64))
        let capturedAuth = LockedAuthRecorder()
        let http = GenerateStubHTTPClient { request in
            let url = try #require(request.url)
            capturedAuth.record(
                host: url.host ?? "",
                authorization: request.value(forHTTPHeaderField: "Authorization")
            )
            let resp = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (pngBytes, resp)
        }

        let deps = AppDependencies.preview(
            credentials: credentials,
            servers: servers,
            http: http,
            imageFiles: ApplicationSupportImageFileStore(directoryURL: galleryDir)
        )
        let appModel = AppModel(dependencies: deps, recoveryStore: recoveryStore)

        let metadata = PendingGenerationMetadata(
            taskID: "remote-task-1",
            params: ImageGenerationParams(model: .v45Full, prompt: "remote recovered"),
            isStreaming: false,
            serverID: relayProfile.id
        )
        try recoveryStore.save(metadata)

        let jsonPayload = Data(
            #"{"data":[{"url":"https://relay.example.com/files/a.png"},{"url":"https://cdn.other.net/b.png"}]}"#.utf8
        )
        let response = try #require(
            HTTPURLResponse(
                url: relayProfile.baseURL.appending(path: "images/generations"),
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )
        )
        await appModel.handleRecoveredBackgroundResponse(
            taskID: "remote-task-1",
            responseData: jsonPayload,
            response: response
        )

        // await 返回时必须已完成磁盘写盘与 SwiftData 入库
        #expect(appModel.gallery.records.count == 2)
        #expect(recoveryStore.load(taskID: "remote-task-1") == nil)
        // 同源携带 Bearer，异源 CDN 绝不泄露 Bearer
        let snapshot = capturedAuth.snapshot()
        #expect(snapshot["relay.example.com"] == "Bearer relay-secret-token")
        #expect(snapshot["cdn.other.net"] == Optional<String>.none)
    }

    @Test("StylePresetStore 逐条容错跳过损坏画风预设记录，避免整库丢失")
    func stylePresetStoreSkipsCorruptedElement() throws {
        let suiteName = "StylePresetStoreTests.Lossy.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let healthy = StylePreset(name: "水彩", positivePrompt: "watercolor", negativePrompt: "lowres")
        let healthyJSON = try String(decoding: JSONEncoder().encode(healthy), as: UTF8.self)
        let mixed = Data("[\(healthyJSON), {\"name\": 42}]".utf8)
        defaults.set(mixed, forKey: "com.incohua.novelnative.stylePresets.v1")

        let store = StylePresetStore(userDefaults: defaults)
        let loaded = store.loadAll()
        #expect(loaded == [healthy])
    }

    @Test("整理提示词不先同步清空联想候选，避免底栏先下沉再弹回，并立即无缝刷新候选")
    func formatActivePromptPreservesSuggestionsWithoutBounce() async throws {
        let pack = InMemoryCooccurrenceDataPackManager(initiallyInstalled: true)
        let settings = TestModelFactory.makeSettingsModel(
            http: OfflineHTTPClient(),
            cooccurrencePack: pack
        )
        settings.load()
        await settings.catalogPacks.refreshCooccurrenceStatus()

        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            cooccurrencePack: pack
        )
        model.activePromptText = "1girl, silver_hair"
        model.scheduleTagSuggestions(for: model.activePromptText, debounceMilliseconds: 0)
        for _ in 0..<40 {
            if !model.tagSuggestions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!model.tagSuggestions.isEmpty)

        // 有改动：同步阶段不能把 tagSuggestions 清空导致联想条卸载弹跳
        #expect(model.formatActivePrompt())
        #expect(model.activePromptText == "1girl, silver hair")
        #expect(!model.tagSuggestions.isEmpty)

        // 随后无改动再次整理：同样保持候选不闪退
        #expect(!model.formatActivePrompt())
        #expect(!model.tagSuggestions.isEmpty)

        // 整理后内容为空时应正常清空候选
        model.activePromptText = ", , {}"
        #expect(model.formatActivePrompt())
        #expect(model.activePromptText.isEmpty)
        #expect(model.tagSuggestions.isEmpty)
    }

    @Test("成图落盘递增完成震动计数，空结果与手动停止不触发完成震动")
    func completionFeedbackCountIncrementsOnlyOnSuccessfulCompletion() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x09])
        let gate = AsyncRequestGate()
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            try await gate.waitForRelease()
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        #expect(model.completionFeedbackCount == 0)

        // 空图片不递增
        model.acceptProducedImages([], usedParams: model.params)
        #expect(model.completionFeedbackCount == 0)

        // 成功落盘递增
        model.acceptProducedImages(
            [GeneratedImage(data: fakePNG, index: 0, format: .png)],
            usedParams: model.params
        )
        #expect(model.completionFeedbackCount == 1)

        // 手动停止不递增
        model.params.prompt = "1girl, moon"
        model.startGeneration()
        for _ in 0..<40 {
            if gate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        model.stopGeneration()
        #expect(model.completionFeedbackCount == 1)
        gate.release()
    }

    @Test("旧版不含 vibeAttachments 的 StylePreset JSON 向后兼容无损解码，新版字段完整往返")
    func stylePresetBackwardCompatibleJSONDecoding() throws {
        let legacyID = UUID()
        let legacyJSON = Data(
            """
            {
              "id": "\(legacyID.uuidString)",
              "name": "旧版厚涂",
              "positivePrompt": "artist:wlop, painterly",
              "negativePrompt": "lowres",
              "thumbnailFileName": "thumb.png",
              "createdAt": 1000
            }
            """.utf8
        )
        let decodedLegacy = try JSONDecoder().decode(StylePreset.self, from: legacyJSON)
        #expect(decodedLegacy.id == legacyID)
        #expect(decodedLegacy.name == "旧版厚涂")
        #expect(decodedLegacy.positivePrompt == "artist:wlop, painterly")
        #expect(decodedLegacy.negativePrompt == "lowres")
        #expect(decodedLegacy.thumbnailFileName == "thumb.png")
        #expect(decodedLegacy.coverImageFileName == nil)
        #expect(decodedLegacy.vibeAttachments.isEmpty)

        let attachment = StylePresetVibeAttachment(
            imageFileName: "recipe-vibe-1.jpg",
            strength: 0.75,
            informationExtracted: 0.85
        )
        let unified = StylePreset(
            name: "统一配方",
            positivePrompt: "",
            coverImageFileName: "recipe-cover-1.jpg",
            vibeAttachments: [attachment]
        )
        let encoded = try JSONEncoder().encode(unified)
        let roundTripped = try JSONDecoder().decode(StylePreset.self, from: encoded)
        #expect(roundTripped == unified)
        #expect(roundTripped.coverImageFileName == "recipe-cover-1.jpg")
        #expect(roundTripped.hasVibeAttachments)
        #expect(!roundTripped.hasPositivePrompt)
    }

    @Test("配方示例图落盘独立 recipeImageFiles 目录，替换、移除与删除配方时自动清理孤立文件")
    func recipeCoverImagePersistenceAndOrphanCleanup() throws {
        let suiteName = "NovelNativeRecipeCoverTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let galleryStore = InMemoryImageFileStore()
        let recipeStore = InMemoryImageFileStore()
        let presetStore = StylePresetStore(userDefaults: defaults)
        let settings = TestModelFactory.makeSettingsModel(imageFiles: galleryStore)
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            imageFiles: galleryStore,
            recipeImageFiles: recipeStore,
            stylePresetStore: presetStore
        )

        let coverA = Data([0x89, 0x50, 0x4E, 0x47, 0x0A, 0x11])
        let coverB = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x22])

        var draft = StylePresetDraft.newBlank()
        draft.name = "赛博水彩"
        draft.positivePrompt = "watercolor, neon"
        draft.setPickedCoverImageData(coverA)
        #expect(draft.hasExplicitCoverImage)

        let saved = try #require(model.saveStylePreset(draft: draft, activate: true))
        let coverFileA = try #require(saved.coverImageFileName)
        #expect(coverFileA.hasPrefix("recipe-cover-"))
        #expect(try galleryStore.totalAllocatedBytes() == 0)
        #expect(try recipeStore.loadImageData(fileName: coverFileA) == coverA)

        // 替换示例图：旧示例图应被清理，新示例图落盘
        var replaceDraft = StylePresetDraft.fromExisting(saved)
        replaceDraft.setPickedCoverImageData(coverB)
        let replaced = try #require(model.saveStylePreset(draft: replaceDraft, activate: true))
        let coverFileB = try #require(replaced.coverImageFileName)
        #expect(coverFileB != coverFileA)
        #expect(try recipeStore.loadImageData(fileName: coverFileB) == coverB)
        #expect(throws: Error.self) {
            _ = try recipeStore.loadImageData(fileName: coverFileA)
        }

        // 移除示例图并保存：清理孤立文件
        var removeCoverDraft = StylePresetDraft.fromExisting(replaced)
        removeCoverDraft.clearCoverImage()
        #expect(!removeCoverDraft.hasExplicitCoverImage)
        let withoutCover = try #require(model.saveStylePreset(draft: removeCoverDraft, activate: true))
        #expect(withoutCover.coverImageFileName == nil)
        #expect(try recipeStore.totalAllocatedBytes() == 0)

        // 再次添加示例图并删除整条配方：同样自动清理
        var reAddDraft = StylePresetDraft.fromExisting(withoutCover)
        reAddDraft.setPickedCoverImageData(coverA)
        let reAdded = try #require(model.saveStylePreset(draft: reAddDraft, activate: true))
        #expect(reAdded.coverImageFileName != nil)
        model.deleteStylePreset(id: reAdded.id)
        #expect(try recipeStore.totalAllocatedBytes() == 0)
    }

    @Test("配方草稿支持纯提示词、纯 Vibe 或两者组合，且落盘独立目录并在编辑/删除时清理孤立文件")
    func recipeVibePersistenceIsolationAndOrphanCleanup() throws {
        var blank = StylePresetDraft.newBlank()
        #expect(!blank.canSave)
        blank.name = "纯 Vibe 配方"
        #expect(!blank.canSave)

        let vibeBytesA = Data([0x89, 0x50, 0x4E, 0x47, 0x0A, 0x01])
        let vibeBytesB = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x02])
        let vibeBytesC = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x03])
        blank.vibeItems = [
            RecipeVibeDraftItem(imageData: vibeBytesA, strength: 0.7, informationExtracted: 0.9),
            RecipeVibeDraftItem(imageData: vibeBytesB, strength: 0.5, informationExtracted: 1.0),
        ]
        #expect(blank.canSave)

        let suiteName = "NovelNativeRecipeStoreTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let galleryStore = InMemoryImageFileStore()
        let recipeStore = InMemoryImageFileStore()
        let presetStore = StylePresetStore(userDefaults: defaults)
        let settings = TestModelFactory.makeSettingsModel(imageFiles: galleryStore)
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            imageFiles: galleryStore,
            recipeImageFiles: recipeStore,
            stylePresetStore: presetStore
        )

        let saved = try #require(model.saveStylePreset(draft: blank, activate: true))
        #expect(saved.vibeAttachments.count == 2)
        #expect(model.canStartGeneration)
        #expect(try galleryStore.totalAllocatedBytes() == 0)
        #expect(try recipeStore.loadImageData(fileName: saved.vibeAttachments[0].imageFileName) == vibeBytesA)
        #expect(try recipeStore.loadImageData(fileName: saved.vibeAttachments[1].imageFileName) == vibeBytesB)

        // 清空图库存储绝不影响配方参考图目录
        try galleryStore.saveImageData(Data([0xAA]), fileName: "gallery.png")
        try galleryStore.removeAllImages()
        #expect(try recipeStore.loadImageData(fileName: saved.vibeAttachments[0].imageFileName) == vibeBytesA)

        // UserDefaults 中仅保存元数据文件名，不存原始图片字节
        let persistedJSON = try #require(defaults.data(forKey: "com.incohua.novelnative.stylePresets.v1"))
        let reloadedPresets = presetStore.loadAll()
        #expect(reloadedPresets.count == 1)
        #expect(reloadedPresets[0].vibeAttachments == saved.vibeAttachments)
        #expect(persistedJSON.count < 2048)

        // 编辑替换：保留第 1 张、移除第 2 张、新增第 3 张 -> 仅清理被移除的第 2 张文件
        let removedFileName = saved.vibeAttachments[1].imageFileName
        let keptFileName = saved.vibeAttachments[0].imageFileName
        var editDraft = StylePresetDraft.fromExisting(saved)
        editDraft.vibeItems.remove(at: 1)
        editDraft.vibeItems.append(RecipeVibeDraftItem(imageData: vibeBytesC, strength: 0.8, informationExtracted: 0.8))
        let updated = try #require(model.saveStylePreset(draft: editDraft, activate: true))
        #expect(updated.vibeAttachments.count == 2)
        #expect(updated.vibeAttachments[0].imageFileName == keptFileName)
        #expect(try recipeStore.loadImageData(fileName: keptFileName) == vibeBytesA)
        #expect(try recipeStore.loadImageData(fileName: updated.vibeAttachments[1].imageFileName) == vibeBytesC)
        #expect(throws: Error.self) {
            _ = try recipeStore.loadImageData(fileName: removedFileName)
        }

        // 删除配方后清理全部孤立文件并取消激活
        model.deleteStylePreset(id: updated.id)
        #expect(model.activeStylePresetID == nil)
        #expect(try recipeStore.totalAllocatedBytes() == 0)
    }

    @Test("在配方 Tab 点击应用并去生成后自动激活配方并切回生成 Tab")
    func appModelApplyRecipeSwitchesToGenerateTab() {
        let appModel = AppModel(dependencies: .preview())
        appModel.selectedTab = .recipe
        let preset = StylePreset(name: "水彩氛围", positivePrompt: "watercolor, soft light")
        appModel.generate.saveStylePreset(preset, activate: false)

        appModel.applyStylePresetAndGoToGenerate(preset.id)
        #expect(appModel.generate.activeStylePresetID == preset.id)
        #expect(appModel.selectedTab == .generate)
    }

    @Test("提示词魔法按钮：未配置引导去设置，配置后透传参数替换并支持一键撤销")
    func magicPromptGenerateUndoAndUnconfiguredGuide() async throws {
        let credentials = InMemoryCredentialStore()
        let llmStore = InMemoryLLMProfileStore()
        let recorder = GenerateStubLLMService(output: "1girl, silver hair, snowfall, glowing lantern")
        let settings = TestModelFactory.makeSettingsModel(
            credentials: credentials,
            llmProfileStore: llmStore,
            llmService: recorder
        )
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "雪夜提灯的银发少女"

        var openedLLMSettings = false
        model.onOpenLLMSettings = {
            openedLLMSettings = true
        }

        // 未配置 AI 模型时弹出设置引导，不改写原文
        model.runMagicPrompt(action: .generate)
        #expect(model.isMagicPromptUnconfiguredAlertPresented)
        #expect(model.positivePrompt == "雪夜提灯的银发少女")

        model.openLLMSettingsFromEditor()
        #expect(openedLLMSettings)

        // 保存带自定义参数的配置并覆写「生成提示词」全局指令后重新触发魔法生成
        var draft = LLMProfileDraft.newProfile()
        draft.name = "DeepSeek"
        draft.baseURLString = "https://api.deepseek.com/v1"
        draft.apiKey = "sk-magic"
        draft.modelID = "deepseek-chat"
        draft.temperature = 0.3
        #expect(settings.llm.saveDraft(draft))
        settings.llm.setScenarioOverride("Prefer concise NovelAI tags", for: .generate)

        model.runMagicPrompt(action: .generate)
        for _ in 0..<40 {
            if !model.isRunningMagicPrompt && model.magicPromptSuccessCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.positivePrompt == "1girl, silver hair, snowfall, glowing lantern")
        #expect(model.canUndoMagicPrompt)
        #expect(recorder.lastCapturedProfile?.temperature == 0.3)
        #expect(recorder.lastCapturedSystemPrompt == "Prefer concise NovelAI tags")

        // 一键撤销完整恢复原文
        model.undoMagicPrompt()
        #expect(model.positivePrompt == "雪夜提灯的银发少女")
        #expect(!model.canUndoMagicPrompt)
    }

    @Test("中文未命中本地词库时自动触发多引擎快速翻译并生成可点击替换的翻译胶囊")
    func chineseFallbackTranslationSuggestion() async throws {
        let translationStore = InMemoryTranslationSettingsStore(
            settings: TranslationSettings(preferredEngine: .bing, autoFallback: true)
        )
        let coordinator = PromptTranslationCoordinator(
            settingsStore: translationStore,
            engines: [
                GenerateStubTranslationEngine(kind: .bing, result: "cyberpunk neon alley")
            ]
        )
        let settings = TestModelFactory.makeSettingsModel(
            translationSettingsStore: translationStore,
            translationCoordinator: coordinator
        )
        settings.load()
        let emptyCatalog = InMemoryTagCatalogRepository(entries: [])
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            tagCatalog: emptyCatalog,
            translationCoordinator: coordinator
        )
        model.positivePrompt = "1girl, 赛博朋克霓虹小巷"

        model.scheduleTagSuggestions(for: model.positivePrompt, debounceMilliseconds: 0)
        for _ in 0..<40 {
            if !model.tagSuggestions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let suggestion = try #require(model.tagSuggestions.first)
        #expect(suggestion.source == .machineTranslation)
        #expect(suggestion.insertionTag == "cyberpunk neon alley")
        #expect(suggestion.localizedTranslation == "赛博朋克霓虹小巷")
        #expect(suggestion.translationEngine == .bing)

        model.applyTagSuggestion(suggestion)
        #expect(model.positivePrompt == "1girl, cyberpunk neon alley, ")
    }

    @Test("MagicPromptState 状态机在运行、取消、完成可撤销、分段隔离与手动编辑后均保持合法转移")
    func magicPromptStateMachineTransitions() async throws {
        let gate = AsyncRequestGate()
        let llmStub = GenerateStubLLMService(
            output: "1girl, silver hair, refined",
            gate: gate
        )
        let settings = TestModelFactory.makeSettingsModel(llmService: llmStub)
        settings.load()

        var draft = LLMProfileDraft.newProfile()
        draft.name = "DeepSeek"
        draft.baseURLString = "https://api.deepseek.com/v1"
        draft.apiKey = "sk-test"
        draft.modelID = "deepseek-chat"
        #expect(settings.llm.saveDraft(draft))

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "银发少女"
        #expect(model.magicPromptState == .idle)
        #expect(!model.isRunningMagicPrompt)
        #expect(!model.canUndoMagicPrompt)

        // 运行中态及取消转移回 .idle
        model.runMagicPrompt(action: .refine)
        #expect(model.magicPromptState == .running(.positive))
        #expect(model.isRunningMagicPrompt)
        for _ in 0..<40 {
            if gate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        model.cancelMagicPrompt()
        #expect(model.magicPromptState == .idle)
        #expect(!model.isRunningMagicPrompt)

        // 放行后完成应停留在 .canUndo(.positive, previousText: "银发少女")
        gate.release()
        model.runMagicPrompt(action: .refine)
        for _ in 0..<40 {
            if !model.isRunningMagicPrompt && model.magicPromptSuccessCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.magicPromptState == .canUndo(.positive, previousText: "银发少女"))
        #expect(model.canUndoMagicPrompt)

        // 切到负向分段时不暴露正向的可撤销状态，切回后恢复
        model.activePromptSegment = .negative
        #expect(!model.canUndoMagicPrompt)
        model.activePromptSegment = .positive
        #expect(model.canUndoMagicPrompt)

        // 手动改写正向提示词会自动销毁撤销备份
        model.positivePrompt = "1girl, edited"
        #expect(model.magicPromptState == .idle)
        #expect(!model.canUndoMagicPrompt)

        // 再次运行后撤销，原文恢复且状态回到 .idle
        model.runMagicPrompt(action: .refine)
        for _ in 0..<40 {
            if !model.isRunningMagicPrompt && model.magicPromptSuccessCount == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.magicPromptState == .canUndo(.positive, previousText: "1girl, edited"))
        model.undoMagicPrompt()
        #expect(model.positivePrompt == "1girl, edited")
        #expect(model.magicPromptState == .idle)
    }

    @Test("GenerateErrorState 与粗粒度阶段标志（isGenerating / hasCompletedArtwork）联动保持单源一致")
    func errorStateAndCoarsePhaseFlagsLifecycle() {
        let model = TestModelFactory.makeGenerateModel()
        #expect(model.errorState == nil)
        #expect(!model.isGenerating)
        #expect(!model.hasCompletedArtwork)

        model.reportAPIError(.insufficientCredits(message: nil))
        #expect(
            model.errorState
                == .insufficientCredits(message: APIErrorMessage.message(for: .insufficientCredits(message: nil)))
        )
        #expect(model.lastErrorWasInsufficientCredits)
        #expect(!model.isGenerating)

        // enterProcessingPhase 自动清理 errorState（包括点数不足标记）并拉起 isGenerating
        model.enterProcessingPhase()
        #expect(model.errorState == nil)
        #expect(!model.lastErrorWasInsufficientCredits)
        #expect(model.isGenerating)
        #expect(!model.hasCompletedArtwork)

        model.reportAPIError(.server(status: 500, message: nil))
        #expect(model.errorState == .general(message: APIErrorMessage.message(for: .server(status: 500, message: nil))))
        #expect(!model.lastErrorWasInsufficientCredits)
        #expect(!model.isGenerating)

        model.dismissError()
        #expect(model.errorState == nil)

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        model.acceptProducedImages(
            [GeneratedImage(data: fakePNG, index: 0, format: .png)],
            usedParams: model.params
        )
        #expect(!model.isGenerating)
        #expect(model.hasCompletedArtwork)
        #expect(model.errorState == nil)
    }

    @Test("多张流式生图按 n_samples=1 逐张请求、实时单图入库并保留用户当前停留页")
    func multiSampleStreamingGeneratesSequentiallyAndPreservesSelectedPage() async throws {
        let pngBytesA = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xA1])
        let pngBytesB = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xB2])
        let pngBytesC = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xC3])
        let payloads = [pngBytesA, pngBytesB, pngBytesC]

        let capturedNSamples = Mutex<[Int]>([])
        let capturedSeeds = Mutex<[UInt32]>([])
        let requestIndex = Mutex<Int>(0)
        let secondGate = AsyncRequestGate()

        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }

            if let body = request.httpBody,
                let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                let params = json["parameters"] as? [String: Any]
            {
                if let nSamples = params["n_samples"] as? Int {
                    capturedNSamples.withLock { $0.append(nSamples) }
                }
                if let seed = params["seed"] as? Int {
                    capturedSeeds.withLock { $0.append(UInt32(seed)) }
                }
            }

            let idx = requestIndex.withLock { value -> Int in
                let current = value
                value += 1
                return current
            }
            if idx == 1 {
                try await secondGate.waitForRelease()
            }

            let b64 = payloads[min(idx, payloads.count - 1)].base64EncodedString()
            let sse =
                "event: newImage\ndata: {\"event_type\":\"final\",\"samp_ix\":0,\"step_ix\":28,\"gen_id\":\"g-\(idx)\",\"image\":\"\(b64)\"}\n\n"
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(sse.utf8), response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = true

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "1girl, starry sky"
        model.params.seed = 200
        model.selectSampleCount(3)

        var ingestedBatches: [[Data]] = []
        model.onImagesProduced = { images, _ in
            ingestedBatches.append(images.map(\.data))
        }

        model.startGeneration()

        for _ in 0..<80 {
            if secondGate.hasEntered, ingestedBatches.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // 第 1 张已实时入库，画布仍处于 generating(totalCount: 3) 且已可查看第 1 张并切换至第 2 张槽位
        #expect(ingestedBatches == [[pngBytesA]])
        #expect(model.phase.isGenerating)
        #expect(model.phase.totalSlotCount == 3)
        #expect(model.phase.availableImages.map(\.data) == [pngBytesA])
        #expect(model.phase.selectedImage?.data == pngBytesA)

        model.selectStagePage(at: 1)
        #expect(model.phase.selectedPageIndex == 1)
        #expect(model.phase.selectedImage == nil)

        secondGate.release()

        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(ingestedBatches == [[pngBytesA], [pngBytesB], [pngBytesC]])
        #expect(capturedNSamples.withLock { $0 } == [1, 1, 1])
        #expect(capturedSeeds.withLock { $0 } == [200, 201, 202])
        #expect(model.phase.availableImages.map(\.data) == payloads)
        #expect(model.phase.selectedPageIndex == 1)
        #expect(model.phase.selectedImage?.data == pngBytesB)
    }

    @Test("多张生图中途手动停止时保留已产出的成图，不丢失前序进度")
    func stopMultiSampleGenerationPreservesAlreadyCompletedImages() async throws {
        let pngFirst = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x11])
        let requestIndex = Mutex<Int>(0)
        let secondGate = AsyncRequestGate()

        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let idx = requestIndex.withLock { value -> Int in
                let current = value
                value += 1
                return current
            }
            if idx == 1 {
                try await secondGate.waitForRelease()
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (pngFirst, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "1girl, afternoon"
        model.selectSampleCount(3)

        model.startGeneration()
        for _ in 0..<80 {
            if secondGate.hasEntered, model.phase.availableImages.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.phase.isGenerating)
        #expect(model.phase.availableImages.count == 1)

        model.stopGeneration()
        secondGate.release()

        #expect(!model.phase.isGenerating)
        #expect(model.phase.availableImages.map(\.data) == [pngFirst])
        #expect(model.phase.selectedImage?.data == pngFirst)
    }

    @Test("BatchGenerationState 综合已完成张数与当前步数估算整体进度比例")
    func batchGenerationEstimatedProgress() {
        let initial = BatchGenerationState(totalCount: 3, completedImages: [], completedSteps: 0)
        #expect(initial.estimatedProgress(totalSteps: 28) == nil)

        let firstHalf = BatchGenerationState(totalCount: 2, completedImages: [], completedSteps: 14)
        let firstProgress = firstHalf.estimatedProgress(totalSteps: 28)
        #expect(firstProgress == 0.25)

        let secondImage = BatchGenerationState(
            totalCount: 2,
            completedImages: [GeneratedImage(data: Data([0x01]), index: 0, format: .png)],
            completedSteps: 14
        )
        let secondProgress = secondImage.estimatedProgress(totalSteps: 28)
        #expect(secondProgress == 0.75)

        let capped = BatchGenerationState(
            totalCount: 1,
            completedImages: [],
            completedSteps: 40
        )
        #expect(capped.estimatedProgress(totalSteps: 28) == 0.95)
    }

    @Test("applyImportedMetadata 完整回填模型、Furry、多角色坐标与采样参数并清空旧参考图")
    func applyImportedMetadataPopulatesParamsAndClearsTransientDrafts() {
        let settings = TestModelFactory.makeSettingsModel()
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.referenceDraft.img2imgSourceData = Data([0x01, 0x02])
        model.activePromptSegment = .negative
        model.activeSheet = .parameters

        let metadata = NovelImageMetadata(
            source: .stealthAlpha,
            width: 1024,
            height: 1536,
            model: .v5Full,
            furryMode: true,
            prompt: "1girl, starry sky, masterpiece",
            negativePrompt: "extra hands",
            qualityToggle: true,
            ucPreset: .light,
            resolution: .largePortrait,
            steps: 28,
            scale: 5.5,
            cfgRescale: 0.2,
            sampler: .dpmpp2M,
            noiseSchedule: .exponential,
            seed: 424_242,
            dynamicThresholding: true,
            characterPrompts: [
                CharacterPrompt(
                    prompt: "silver hair",
                    negativePrompt: "angry",
                    center: PromptCoordinates(x: 0.3, y: 0.7)
                )
            ],
            autoCharacterPositions: false
        )

        model.applyImportedMetadata(metadata)

        #expect(model.params.model == .v5Full)
        #expect(model.params.furryMode == true)
        #expect(model.params.prompt == "1girl, starry sky, masterpiece")
        #expect(model.params.negativePrompt == "extra hands")
        #expect(model.params.ucPreset == .light)
        #expect(model.params.resolution == .largePortrait)
        #expect(model.params.scale == 5.5)
        #expect(model.params.cfgRescale == 0.2)
        #expect(model.params.sampler == .dpmpp2M)
        #expect(model.params.noiseSchedule == .exponential)
        #expect(model.params.seed == 424_242)
        #expect(model.params.characterPrompts.count == 1)
        #expect(model.params.characterPrompts[0].center == PromptCoordinates(x: 0.3, y: 0.7))
        #expect(model.referenceDraft.img2imgSourceData == nil)
        #expect(model.activePromptSegment == .positive)
        #expect(model.activeSheet == nil)
    }

    @Test("导入纯 encoding 官方 .naiv4vibe 发起 V4.5 生图时零次调用 /ai/encode-vibe 且估算编码费为 0")
    func preencodedVibeSkipsEncodeEndpointAndChargesZeroAnlas() async throws {
        let preencodedVector = Data("preencoded-v45-full-vector".utf8)
        let vibeFile = try #require(
            VibeTransferFile.makePreencoded(
                encodedData: preencodedVector,
                model: .v45Full,
                informationExtracted: 0.85,
                strength: 0.65,
                name: "水彩夕阳"
            )
        )
        let fakePNG = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])

        let encodeCallCount = Mutex(0)
        let capturedRefImages = Mutex<[String]>([])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("encode-vibe") {
                encodeCallCount.withLock { $0 += 1 }
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (Data("unexpected-online-encode".utf8), response)
            }
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            if let body = request.httpBody,
                let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                let paramsDict = json["parameters"] as? [String: Any],
                let refs = paramsDict["reference_image_multiple"] as? [String]
            {
                capturedRefImages.withLock { $0 = refs }
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.model = .v45Full
        model.params.prompt = "1girl, sunset"
        model.importVibeDocumentToReferences(.single(vibeFile))

        let baselineCost = AnlasCalculator.estimateSequentialCost(
            for: model.params, isOpus: false, uncachedVibeCount: 0)
        #expect(model.estimatedAnlas == baselineCost)

        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(encodeCallCount.withLock { $0 } == 0)
        #expect(capturedRefImages.withLock { $0 } == [preencodedVector.base64EncodedString()])
        #expect(model.vibeCacheHitCount == 1)
    }

    @Test("旧版 StylePreset 与 StylePresetVibeAttachment JSON 零迁移无缝解码")
    func legacyStylePresetJSONDecodesWithoutPreencodedFields() throws {
        let presetID = UUID()
        let attachmentID = UUID()
        let legacyJSON = """
            {
              "id": "\(presetID.uuidString)",
              "name": "老版本配方",
              "positivePrompt": "artist:wlop, painterly",
              "negativePrompt": "lowres",
              "coverImageFileName": "cover.jpg",
              "vibeAttachments": [
                {
                  "id": "\(attachmentID.uuidString)",
                  "imageFileName": "legacy-vibe.jpg",
                  "strength": 0.6,
                  "informationExtracted": 1.0
                }
              ]
            }
            """
        let decoded = try JSONDecoder().decode(StylePreset.self, from: Data(legacyJSON.utf8))
        #expect(decoded.id == presetID)
        #expect(decoded.vibeAttachments.count == 1)
        let attachment = try #require(decoded.vibeAttachments.first)
        #expect(attachment.imageFileName == "legacy-vibe.jpg")
        #expect(attachment.preencodedFileName == nil)
        #expect(attachment.preencodedModelKeys.isEmpty)
        #expect(attachment.isEncodingOnly == false)
    }

    @Test("未编码配方首次生图自动落盘回填 .naiv4vibe，冷启动重建 GenerateModel 后不再重复调用编码接口")
    func recipeVibeFirstEncodePersistsForZeroCostColdRestart() async throws {
        let sampleImage = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
        let encodedVector = Data("persisted-online-vibe-vector".utf8)
        let encodeCount = Mutex(0)
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("encode-vibe") {
                encodeCount.withLock { $0 += 1 }
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (encodedVector, response)
            }
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (sampleImage, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let recipeFiles = InMemoryImageFileStore()
        let presetStore = StylePresetStore(userDefaults: defaults)
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let firstSessionModel = TestModelFactory.makeGenerateModel(
            settings: settings,
            recipeImageFiles: recipeFiles,
            stylePresetStore: presetStore
        )
        var draft = StylePresetDraft.newBlank()
        draft.name = "油画氛围"
        draft.positivePrompt = "painterly"
        draft.vibeItems = [RecipeVibeDraftItem(imageData: sampleImage, strength: 0.7, informationExtracted: 1.0)]
        let saved = try #require(firstSessionModel.saveStylePreset(draft: draft, activate: true))

        firstSessionModel.params.model = .v45Full
        firstSessionModel.params.prompt = "1girl"
        firstSessionModel.startGeneration()
        for _ in 0..<80 {
            if case .completed = firstSessionModel.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(encodeCount.withLock { $0 } == 1)

        // 模拟冷启动：使用全新空内存缓存的 GenerateModel 实例再次生图
        let coldRestartModel = TestModelFactory.makeGenerateModel(
            settings: settings,
            recipeImageFiles: recipeFiles,
            stylePresetStore: presetStore
        )
        coldRestartModel.selectStylePreset(saved.id)
        coldRestartModel.params.model = .v45Full
        coldRestartModel.params.prompt = "1girl, night"

        let updatedPreset = try #require(coldRestartModel.activeStylePreset)
        #expect(updatedPreset.hasPreencodedVibes == true)
        #expect(updatedPreset.vibeAttachments.first?.preencodedModelKeys == [VibeModelKey.v45Full])

        coldRestartModel.startGeneration()
        for _ in 0..<80 {
            if case .completed = coldRestartModel.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(encodeCount.withLock { $0 } == 1)
        #expect(coldRestartModel.vibeCacheHitCount == 1)
    }

    @Test("PNG 配方分享卡渲染导出再导入后 100% 还原标题、提示词、无外框封面与预编码 Vibe")
    func recipeShareCardPNGRoundTripRestoresRecipeAndPreencodedVibe() async throws {
        let samplePNG = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
        let recipeFiles = InMemoryImageFileStore()
        let galleryFiles = InMemoryImageFileStore()
        try recipeFiles.saveImageData(samplePNG, fileName: "cover.png")

        let vector = Data("share-card-preencoded-vector".utf8)
        let vibeFile = try #require(
            VibeTransferFile.makePreencoded(
                encodedData: vector,
                model: .v45Full,
                informationExtracted: 0.9,
                strength: 0.7,
                thumbnailData: samplePNG,
                name: "霓虹水彩"
            )
        )
        let vibeJSON = try VibeTransferDocument.single(vibeFile).encode()
        try recipeFiles.saveImageData(vibeJSON, fileName: "vibe-enc.naiv4vibe")

        let preset = StylePreset(
            name: "霓虹赛博配方",
            positivePrompt: "artist:wlop, cyberpunk lighting, painterly",
            negativePrompt: "blurry, flat",
            coverImageFileName: "cover.png",
            vibeAttachments: [
                StylePresetVibeAttachment(
                    imageFileName: "",
                    strength: 0.7,
                    informationExtracted: 0.9,
                    displayName: "霓虹水彩",
                    preencodedFileName: "vibe-enc.naiv4vibe",
                    preencodedModelKeys: [VibeModelKey.v45Full],
                    isEncodingOnly: true
                )
            ]
        )

        let cardPNG = try await RecipeShareCardRenderer.buildRecipeCardPNG(
            for: preset,
            galleryImageFiles: galleryFiles,
            recipeImageFiles: recipeFiles
        )
        let importResult = try await RecipeAndVibeImportLoader.loadForRecipeTab(from: cardPNG)
        guard case .recipeCard(let restoredPayload) = importResult else {
            Issue.record("预期导入结果识别为 PNG 配方分享卡")
            return
        }

        let restoredDraft = StylePresetDraft.fromRecipeCardPayload(restoredPayload)
        #expect(restoredDraft.name == "霓虹赛博配方")
        #expect(restoredDraft.positivePrompt == "artist:wlop, cyberpunk lighting, painterly")
        #expect(restoredDraft.negativePrompt == "blurry, flat")
        #expect(restoredDraft.coverImageData != nil)
        #expect(restoredDraft.vibeItems.count == 1)
        #expect(restoredDraft.vibeItems[0].isEncodingOnly == true)
        #expect(restoredDraft.vibeItems[0].preencodedFile?.resolveEncoding(for: .v45Full)?.data == vector)
    }

    @Test("默认随机种子模式下多张生图为每张分配合法区间内的随机种子且不锁死 params.seed")
    func randomSeedModeGeneratesValidSeedsPerSampleWithoutLocking() async throws {
        let pngBytes = [
            Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01]),
            Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x02]),
            Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x03]),
        ]
        let capturedSeeds = Mutex<[UInt32]>([])
        let requestIndex = Mutex<Int>(0)

        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }

            if let body = request.httpBody,
                let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                let params = json["parameters"] as? [String: Any],
                let seed = params["seed"] as? Int
            {
                capturedSeeds.withLock { $0.append(UInt32(seed)) }
            }

            let idx = requestIndex.withLock { value -> Int in
                let current = value
                value += 1
                return current
            }
            let b64 = pngBytes[min(idx, pngBytes.count - 1)].base64EncodedString()
            let sse =
                "event: newImage\ndata: {\"event_type\":\"final\",\"samp_ix\":0,\"step_ix\":28,\"gen_id\":\"r-\(idx)\",\"image\":\"\(b64)\"}\n\n"
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (Data(sse.utf8), response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = true

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "1girl, spring breeze"
        model.selectSampleCount(3)
        #expect(model.fixedSeed == nil)
        #expect(!model.isSeedLocked)
        #expect(!model.hasAnyFloatingAttachment)

        model.startGeneration()

        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let seeds = capturedSeeds.withLock { $0 }
        #expect(seeds.count == 3)
        for seed in seeds {
            #expect((1...ImageGenerationParams.maxSeed).contains(seed))
        }
        #expect(model.phase.availableImages.compactMap(\.seed) == seeds.map(Int.init))
        #expect(model.fixedSeed == nil)
        #expect(!model.isSeedLocked)
        #expect(!model.hasAnyFloatingAttachment)
    }

    @Test("四态种子模式循环、递增递减逐张步进、手动输入与同款生成自动锁定")
    func fourStateSeedModeCycleAndStepping() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x77])
        let capturedSeeds = Mutex<[UInt32]>([])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            var requestSeed = 777_888
            if let body = request.httpBody,
                let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                let params = json["parameters"] as? [String: Any],
                let seed = params["seed"] as? Int
            {
                requestSeed = seed
                capturedSeeds.withLock { $0.append(UInt32(seed)) }
            }
            let payload = Data(
                "{\"images\":[{\"image\":\"\(fakePNG.base64EncodedString())\",\"seed\":\(requestSeed)}]}".utf8
            )
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (payload, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        settings.streamingEnabled = false

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "1girl, neon night"

        // 手动输入指定进入递增模式：首轮从刚输入的 1000 起步，二轮顺延到 1002、1003
        model.applyManualSeed(1_000, mode: .increment)
        #expect(model.seedMode == .increment)
        #expect(model.fixedSeed == 1_000)
        #expect(model.hasAnyFloatingAttachment)

        model.selectSampleCount(2)
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedSeeds.withLock { $0 } == [1_000, 1_001])
        #expect(model.fixedSeed == 1_001)

        capturedSeeds.withLock { $0.removeAll() }
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedSeeds.withLock { $0 } == [1_002, 1_003])
        #expect(model.fixedSeed == 1_003)

        // 轻点循环到递减（-1）：不指定 mode 的手动改号保留递减态，首轮从新号 500 递减
        capturedSeeds.withLock { $0.removeAll() }
        model.cycleSeedMode()
        #expect(model.seedMode == .decrement)
        model.applyManualSeed(500)
        #expect(model.seedMode == .decrement)
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedSeeds.withLock { $0 } == [500, 499])
        #expect(model.fixedSeed == 499)

        capturedSeeds.withLock { $0.removeAll() }
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedSeeds.withLock { $0 } == [498, 497])
        #expect(model.fixedSeed == 497)

        // 再轻点回到随机态
        model.cycleSeedMode()
        #expect(model.seedMode == .random)
        #expect(model.fixedSeed == nil)
        #expect(!model.hasAnyFloatingAttachment)

        // 图库同款生成自动进入固定态，并在悬浮状态条展示锁定种子芯片
        let snapshot = GalleryGenerationSnapshot(
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl, sunset"),
            actualSeed: 3_849_201_944
        )
        model.applyGallerySnapshot(snapshot)
        #expect(model.seedMode == .locked)
        #expect(model.fixedSeed == 3_849_201_944)
        #expect(model.hasAnyFloatingAttachment)

        // 摇号与编辑种子直达路由
        model.randomizeFixedSeed()
        let rolled = try #require(model.fixedSeed)
        #expect((1...ImageGenerationParams.maxSeed).contains(rolled))
        #expect(model.seedMode == .locked)

        model.setSeedMode(.increment)
        model.openSeedParameters()
        #expect(model.activeSheet == .seedEditor)
        #expect(model.seedMode == .increment)
        #expect(model.fixedSeed == rolled)

        model.resetParameters()
        #expect(model.seedMode == .random)
        #expect(model.fixedSeed == nil)
        #expect(!model.hasAnyFloatingAttachment)

        model.openSeedParameters()
        #expect(model.activeSheet == .seedEditor)
        #expect(model.seedMode == .locked)
        #expect(model.fixedSeed != nil)

        model.resetParameters()
        model.activeSheet = nil
        #expect(model.seedMode == .random)
        #expect(model.fixedSeed == nil)
        #expect(!model.hasAnyFloatingAttachment)
    }

    @Test("生成页先选图后分流：普通图片直入参考图草稿，.naiv4vibe 识别为 Vibe 文档，提示词粘贴自动拼接逗号")
    func unifiedGenerateMediaIntakeAndPromptPaste() async throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        let plainPNG = renderer.pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }

        let plainOutcome = try await ImageMetadataImportLoader.loadForGenerateIntake(from: plainPNG)
        guard case .plainImage(let normalized) = plainOutcome else {
            Issue.record("无元数据普通图片应分流为 .plainImage")
            return
        }
        #expect(!normalized.isEmpty)

        let vibeJSON = """
            {
              "identifier": "novelai-vibe-transfer",
              "version": 1,
              "type": "encoding",
              "id": "vibe-test-id",
              "encodings": {
                "v4-5full": {
                  "d0": {
                    "encoding": "AAAA",
                    "params": { "information_extracted": 1.0 }
                  }
                }
              },
              "importInfo": {
                "model": "nai-diffusion-4-5-full",
                "information_extracted": 1.0,
                "strength": 0.65
              }
            }
            """
        let vibeOutcome = try await ImageMetadataImportLoader.loadForGenerateIntake(from: Data(vibeJSON.utf8))
        if case .vibeDocument(let document) = vibeOutcome {
            #expect(document.files.count == 1)
        } else {
            Issue.record(".naiv4vibe JSON 应分流为 .vibeDocument")
        }

        let settings = TestModelFactory.makeSettingsModel()
        let model = TestModelFactory.makeGenerateModel(settings: settings)

        model.stagePickedReferenceImage(normalized, mode: .vibe)
        #expect(model.activeSheet == .references)
        #expect(model.referenceDraft.mode == .vibe)
        #expect(model.referenceDraft.vibeItems.count == 1)

        model.stagePickedReferenceImage(normalized, mode: .character)
        #expect(model.referenceDraft.mode == .character)
        #expect(model.referenceDraft.characterSourceData == normalized)
        #expect(model.params.directorReferences.count == 1)

        model.stagePickedReferenceImage(normalized, mode: .img2img)
        #expect(model.referenceDraft.mode == .img2img)
        #expect(model.params.img2img?.sourceImageData == normalized)

        #expect(!model.pastePromptText("   "))
        #expect(model.pastePromptText("1girl, silver hair"))
        #expect(model.positivePrompt == "1girl, silver hair")
        #expect(model.pastePromptText("serafuku"))
        #expect(model.positivePrompt == "1girl, silver hair, serafuku")
    }

    @Test("V5 能力矩阵门控：仅含 Vibe 的空词配方不放行、参考模式仅剩图生图、V5 Medium 快照归一化实际生效参数")
    func v5CapabilityMatrixAndSnapshotNormalization() throws {
        let recipeFiles = InMemoryImageFileStore()
        try recipeFiles.saveImageData(Data([0x89, 0x50, 0x4E, 0x47, 0x01]), fileName: "vibe-only.png")
        let vibeOnlyPreset = StylePreset(
            name: "纯 Vibe 配方",
            positivePrompt: "",
            vibeAttachments: [StylePresetVibeAttachment(imageFileName: "vibe-only.png")]
        )
        let model = TestModelFactory.makeGenerateModel(
            recipeImageFiles: recipeFiles,
            stylePresetStore: .inMemory([vibeOnlyPreset])
        )
        model.selectStylePreset(vibeOnlyPreset.id)
        model.params.model = .v45Full
        #expect(model.canStartGeneration == true)
        #expect(model.supportedReferenceModes == [.vibe, .character, .img2img])

        model.referenceDraft = ReferenceDraft(
            mode: .vibe,
            vibeItems: [VibeSourceItem(sourceImageData: Data([0xAA, 0xBB]))]
        )
        #expect(model.hasActiveReferenceImages == true)

        model.selectModel(.v5Full)
        #expect(model.canStartGeneration == false)
        #expect(model.supportedReferenceModes == [.character, .img2img])
        #expect(model.hasActiveReferenceImages == false)
        #expect(model.activeReferenceCount == 0)

        // V5 忽略噪声调度，改 noiseSchedule 不应点亮自定义采样参数指示
        model.params.noiseSchedule = .exponential
        #expect(!model.hasCustomSamplingParameters)

        // V5 Medium 快照应保存实际生效的 14 步 / Euler Ancestral / Heavy / 空负向词
        let rawMediumParams = ImageGenerationParams(
            model: .v5FullMedium,
            prompt: "1girl, morning light",
            negativePrompt: "extra fingers",
            ucPreset: .none,
            steps: 36,
            scale: 5.5,
            cfgRescale: 0.35,
            sampler: .dpmpp2M,
            noiseSchedule: .exponential,
            dynamicThresholding: true,
            skipCfgAboveSigma: 19.0,
            characterPrompts: [
                CharacterPrompt(prompt: "blue eyes", negativePrompt: "angry", center: .center)
            ]
        )
        let snapshot = GalleryGenerationSnapshot(params: rawMediumParams, actualSeed: 123_456)
        #expect(snapshot.model == .v5FullMedium)
        #expect(snapshot.steps == 14)
        #expect(snapshot.sampler == .eulerAncestral)
        #expect(snapshot.noiseSchedule == .karras)
        #expect(snapshot.ucPreset == .heavy)
        #expect(snapshot.negativePrompt.isEmpty)
        #expect(snapshot.cfgRescale == 0.0)
        #expect(snapshot.dynamicThresholding == false)
        #expect(snapshot.skipCfgAboveSigma == nil)
        #expect(snapshot.characterPrompts.first?.negativePrompt.isEmpty == true)
    }

    @Test("流式 HTTP 501 (.server) 自动降级同步生图，OpenAI /v1 跳过 encodeVibe 并门控参考图与精修")
    func stream501FallsBackToSyncAndOpenAISkipsVibeEncoding() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let requestedPaths = Mutex<[String]>([])
        let http501 = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let path = url.path()
            requestedPaths.withLock { $0.append(path) }
            if path.contains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            if path.contains("generate-image-stream") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 501, httpVersion: nil, headerFields: nil)
                )
                return (Data("{\"message\":\"Not Implemented\"}".utf8), response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http501)
        settings.load()
        settings.streamingEnabled = true

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.prompt = "1girl, neon rain"
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let paths = requestedPaths.withLock { $0 }
        #expect(paths.contains(where: { $0.contains("generate-image-stream") }))
        #expect(paths.contains(where: { $0.hasSuffix("/ai/generate-image") }))
        #expect(model.phase.selectedImage?.data == fakePNG)

        // OpenAI /v1 服务带含未编码 Vibe 配方发图时：零次调用 encode-vibe，直接走 /v1/images/generations
        let openAIServer = try ServerProfile.custom(
            name: "OpenAI 中转",
            baseURLString: "https://relay.example.com/v1",
            apiStyle: .openAIImages
        )
        let encodeCount = Mutex(0)
        let openAIPaths = Mutex<[String]>([])
        let openAIHTTP = GenerateStubHTTPClient { request in
            let url = request.url ?? openAIServer.baseURL
            let path = url.path()
            openAIPaths.withLock { $0.append(path) }
            if path.contains("encode-vibe") {
                encodeCount.withLock { $0 += 1 }
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 501, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            if path.contains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let b64 = fakePNG.base64EncodedString()
            let json = Data("{\"data\":[{\"b64_json\":\"\(b64)\"}]}".utf8)
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (json, response)
        }
        let openAIServers = InMemoryServerProfileStore(
            customProfiles: [openAIServer],
            selectedServerID: openAIServer.id
        )
        let openAICreds = InMemoryCredentialStore(tokens: [openAIServer.id: "sk-relay"])
        let openAISettings = TestModelFactory.makeSettingsModel(
            credentials: openAICreds,
            servers: openAIServers,
            http: openAIHTTP
        )
        openAISettings.load()

        let recipeFiles = InMemoryImageFileStore()
        try recipeFiles.saveImageData(fakePNG, fileName: "recipe-vibe.png")
        let presetWithVibe = StylePreset(
            name: "带图配方",
            positivePrompt: "watercolor",
            vibeAttachments: [StylePresetVibeAttachment(imageFileName: "recipe-vibe.png")]
        )
        let openAIModel = TestModelFactory.makeGenerateModel(
            settings: openAISettings,
            recipeImageFiles: recipeFiles,
            stylePresetStore: .inMemory([presetWithVibe])
        )
        openAIModel.selectStylePreset(presetWithVibe.id)
        openAIModel.params.prompt = "1girl"

        #expect(!openAIModel.supportsReferenceImagesForActiveServer)
        #expect(!openAIModel.supportsImageToolsForActiveServer)
        #expect(!openAIModel.supportsImg2ImgForActiveServer)

        openAIModel.startGeneration()
        for _ in 0..<80 {
            if case .completed = openAIModel.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(encodeCount.withLock { $0 } == 0)
        #expect(openAIPaths.withLock { $0 }.contains(where: { $0.contains("images/generations") }))
        #expect(openAIModel.phase.selectedImage?.data == fakePNG)
    }

    @Test("种子 +1 失败重试不跳号；同款与导入重置种子模式与配方；参数重置同步清空参考图与重绘蒙版")
    func seedFailureRetryPreservesSeedAndStateResetsCleanly() async throws {
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])
        let attemptCount = Mutex(0)
        let capturedSeeds = Mutex<[Int]>([])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().contains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            if let body = request.httpBody,
                let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                let params = json["parameters"] as? [String: Any],
                let seed = params["seed"] as? Int
            {
                capturedSeeds.withLock { $0.append(seed) }
            }
            let currentAttempt = attemptCount.withLock { count -> Int in
                count += 1
                return count
            }
            if currentAttempt == 1 {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)
                )
                return (Data("{\"message\":\"Temporary Error\"}".utf8), response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http)
        settings.load()
        settings.streamingEnabled = false

        let preset = StylePreset(name: "旧配方", positivePrompt: "cinematic")
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            stylePresetStore: .inMemory([preset])
        )
        model.params.prompt = "1girl, snow"
        model.setSeedMode(.increment)
        model.applyManualSeed(700)

        // 首次失败：不应推进种子也不应消费 pendingFreshManualSeed
        model.startGeneration()
        for _ in 0..<80 {
            if model.errorState != nil && !model.isGenerating { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(model.fixedSeed == 700)
        #expect(capturedSeeds.withLock { $0 } == [700])

        // 重试成功：仍以 700 生成
        model.dismissError()
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedSeeds.withLock { $0 } == [700, 700])
        #expect(model.fixedSeed == 700)

        // 下一轮成功：自然递增到 701
        model.startGeneration()
        for _ in 0..<80 {
            if model.fixedSeed == 701 && !model.isGenerating { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(capturedSeeds.withLock { $0 } == [700, 700, 701])
        #expect(model.fixedSeed == 701)

        // 递增态 + 激活配方下调用 applyGallerySnapshot：种子模式复位为 .locked，清空 activeStylePresetID
        model.selectStylePreset(preset.id)
        let snapshot = GalleryGenerationSnapshot(
            params: ImageGenerationParams(model: .v45Full, prompt: "1boy"),
            actualSeed: 888_888
        )
        model.applyGallerySnapshot(snapshot)
        #expect(model.seedMode == .locked)
        #expect(model.fixedSeed == 888_888)
        #expect(model.activeStylePresetID == nil)

        // 递增态 + 激活配方下调用 applyImportedMetadata：同样复位为 .locked 且清配方
        model.setSeedMode(.decrement)
        model.selectStylePreset(preset.id)
        let imported = NovelImageMetadata(
            source: .pngTextChunk,
            width: 832,
            height: 1216,
            model: .v45Full,
            prompt: "1girl",
            seed: 999_999
        )
        model.applyImportedMetadata(imported)
        #expect(model.seedMode == .locked)
        #expect(model.fixedSeed == 999_999)
        #expect(model.activeStylePresetID == nil)

        // resetParameters 同步清空 referenceDraft 与 inpaintMaskState
        model.referenceDraft = ReferenceDraft(
            mode: .vibe,
            vibeItems: [VibeSourceItem(sourceImageData: fakePNG)]
        )
        model.inpaintMaskState.appendStroke(
            MaskStroke(
                points: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.5, y: 0.5)],
                normalizedLineWidth: 0.1,
                isEraser: false
            )
        )
        model.resetParameters()
        #expect(model.referenceDraft == ReferenceDraft())
        #expect(!model.inpaintMaskState.hasPaintedRegion)
    }

    @Test("配方 Vibe 调整信息提取度后立即失效预编码计费缓存，准确预估 +2 Anlas")
    func recipeVibeExtractionLevelChangeInvalidatesPreencodedEstimate() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let sourcePNG = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format).pngData { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let encodedVector = Data("vibe-encoded-at-100".utf8)
        let encodeCount = Mutex(0)
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().contains("encode-vibe") {
                encodeCount.withLock { $0 += 1 }
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (encodedVector, response)
            }
            if url.path().contains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (sourcePNG, response)
        }

        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http)
        settings.load()
        settings.streamingEnabled = false

        let recipeFiles = InMemoryImageFileStore()
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            recipeImageFiles: recipeFiles
        )
        model.params.model = .v45Full
        model.params.prompt = "1girl, moonlight"

        var draft = StylePresetDraft.newBlank()
        draft.name = "月光水彩"
        draft.positivePrompt = "watercolor"
        draft.vibeItems = [
            RecipeVibeDraftItem(imageData: sourcePNG, strength: 0.6, informationExtracted: 1.0)
        ]
        let saved = try #require(model.saveStylePreset(draft: draft, activate: true))
        let baselineCost = AnlasCalculator.estimateSequentialCost(
            for: model.params, isOpus: false, uncachedVibeCount: 0)
        #expect(model.estimatedAnlas == baselineCost + 2)

        // 首次生成后自动持久化 preencodedSignatures = ["v4-5full@100"]，估算不再加 2 Anlas
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(encodeCount.withLock { $0 } == 1)
        #expect(model.estimatedAnlas == baselineCost)

        // 编辑配方将 informationExtracted 从 1.0 改为 0.6 并保存：缓存签名不匹配，估算立即恢复 +2 Anlas
        let updatedPreset = try #require(model.stylePresets.first(where: { $0.id == saved.id }))
        var editedDraft = StylePresetDraft.fromExisting(updatedPreset)
        editedDraft.vibeItems[0].informationExtracted = 0.6
        _ = model.saveStylePreset(draft: editedDraft, activate: true)
        #expect(model.estimatedAnlas == baselineCost + 2)
    }

    @Test("图库存配方将封面独立复制到配方目录，清空图库后封面依然完整可读")
    func savingGalleryRecordAsStylePresetCopiesCoverIndependently() throws {
        let galleryFiles = InMemoryImageFileStore()
        let recipeFiles = InMemoryImageFileStore()
        let coverBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x42])
        try galleryFiles.saveImageData(coverBytes, fileName: "gallery-item-1.png")

        let record = GalleryRecord(
            fileName: "gallery-item-1.png",
            formatRawValue: "png",
            width: 832,
            height: 1216,
            modelIdentifier: "nai-diffusion-4-5-full",
            prompt: "1girl, watercolor, masterpiece",
            negativePrompt: "lowres",
            snapshotData: Data()
        )
        let model = TestModelFactory.makeGenerateModel(
            imageFiles: galleryFiles,
            recipeImageFiles: recipeFiles
        )
        var draft = StylePresetDraft.fromGalleryRecord(record)
        draft.name = "图库提取水彩"
        let preset = try #require(model.saveStylePreset(draft: draft, activate: false))

        let independentCover = try #require(preset.coverImageFileName)
        #expect(preset.thumbnailFileName == nil)

        // 模拟清空图库后，配方封面仍在 recipeImageFiles 中可读
        try galleryFiles.removeAllImages()
        let persistedCover = try recipeFiles.loadImageData(fileName: independentCover)
        #expect(persistedCover == coverBytes)
    }

    @Test("内存警告释放历史回退快照与内存 Vibe 缓存且不影响当前画布")
    func memoryWarningClearsVolatileCaches() {
        let model = TestModelFactory.makeGenerateModel()
        let img = GeneratedImage(data: Data([0x89, 0x50, 0x4E, 0x47]), index: 0, format: .png)
        model.acceptProducedImages([img], usedParams: model.params)
        #expect(model.phase.selectedImage?.data == img.data)

        model.handleMemoryWarning()
        #expect(model.phase.selectedImage?.data == img.data)
    }

    @Test("魔法提示词支持自定义预设与空框临时自定义指令，并记录历史与支持单步撤销")
    func magicPromptCustomPresetAndEphemeralInstruction() async throws {
        let profile = LLMProfile(
            name: "OpenAI",
            baseURLString: "https://api.openai.com/v1",
            modelID: "gpt-4o-mini"
        )
        let credentials = InMemoryCredentialStore(tokens: [profile.id: "sk-valid"])
        let llmStore = InMemoryLLMProfileStore(profiles: [profile], activeProfileID: profile.id)
        let stubLLM = GenerateStubLLMService(output: "1girl, rainy night, neon street")
        let settings = TestModelFactory.makeSettingsModel(
            credentials: credentials,
            llmProfileStore: llmStore,
            llmService: stubLLM
        )
        settings.load()

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = ""

        // 1. 空白框允许直接执行临时自定义指令，并记录历史且可撤销回空串
        model.runMagicPrompt(.customInstruction("  画一个雨夜霓虹少女  "))
        for _ in 0..<80 {
            if !model.isRunningMagicPrompt { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.positivePrompt == "1girl, rainy night, neon street")
        #expect(stubLLM.lastCapturedInstruction == "画一个雨夜霓虹少女")
        #expect(settings.llm.recentCustomInstructions == ["画一个雨夜霓虹少女"])
        #expect(model.canUndoMagicPrompt)

        model.undoMagicPrompt()
        #expect(model.positivePrompt.isEmpty)
        #expect(!model.canUndoMagicPrompt)

        // 2. 空白临时指令被拦截且不污染历史；空框执行自定义预设报 emptyPrompt
        model.runMagicPrompt(.customInstruction("   "))
        #expect(model.actionAlertMessage == APIErrorMessage.message(forLLMError: .emptyInstruction))
        #expect(settings.llm.recentCustomInstructions == ["画一个雨夜霓虹少女"])
        model.dismissActionAlert()

        let preset = AIPromptPreset(
            name: "厚涂风",
            kind: .textTransform,
            systemPrompt: "Convert into painterly impasto tags."
        )
        model.runMagicPrompt(.preset(preset))
        #expect(model.actionAlertMessage == APIErrorMessage.message(forLLMError: .emptyPrompt))
        model.dismissActionAlert()

        // 3. 自定义文本预设将专属 systemPrompt 精准送达服务层
        model.positivePrompt = "1girl, serafuku"
        model.runMagicPrompt(.preset(preset))
        for _ in 0..<80 {
            if !model.isRunningMagicPrompt { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(stubLLM.lastCapturedSystemPrompt == "Convert into painterly impasto tags.")
        #expect(model.positivePrompt == "1girl, rainy night, neon street")
        #expect(model.canUndoMagicPrompt)

        // 4. 跳转「管理 AI 指令」回调自动收起编辑态并清空撤销快照
        var didOpenAIPromptSettings = false
        model.onOpenAIPromptSettings = { didOpenAIPromptSettings = true }
        model.isPromptEditing = true
        model.openAIPromptSettingsFromEditor()
        #expect(didOpenAIPromptSettings)
        #expect(!model.isPromptEditing)
        #expect(!model.canUndoMagicPrompt)
    }

    @Test("临时自定义指令执行中途可主动取消且不弹错、不覆盖原文")
    func customInstructionCancellationIsClean() async throws {
        let profile = LLMProfile(
            name: "OpenAI",
            baseURLString: "https://api.openai.com/v1",
            modelID: "gpt-4o-mini"
        )
        let credentials = InMemoryCredentialStore(tokens: [profile.id: "sk-valid"])
        let llmStore = InMemoryLLMProfileStore(profiles: [profile], activeProfileID: profile.id)
        let gate = AsyncRequestGate()
        let stubLLM = GenerateStubLLMService(output: "should not apply", gate: gate)
        let settings = TestModelFactory.makeSettingsModel(
            credentials: credentials,
            llmProfileStore: llmStore,
            llmService: stubLLM
        )
        settings.load()

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "1girl, blue sky"
        model.runMagicPrompt(.customInstruction("改成日落海滩"))
        #expect(model.isRunningMagicPrompt)

        model.cancelMagicPrompt()
        await gate.release()
        try await Task.sleep(for: .milliseconds(30))

        #expect(!model.isRunningMagicPrompt)
        #expect(model.positivePrompt == "1girl, blue sky")
        #expect(model.actionAlertMessage == nil)
    }

    @Test("ReferenceImageNormalizer 按 V4.5 官方画布黑边居中规整并支持重绘精确尺寸对齐")
    func normalizesV45DirectorReferenceAndExactResizeDimensions() async throws {
        let portraitRaw = try makeSolidPNG(width: 200, height: 400)
        let landscapeRaw = try makeSolidPNG(width: 400, height: 200)
        let squareRaw = try makeSolidPNG(width: 300, height: 300)

        let paddedPortrait = try #require(await ReferenceImageNormalizer.normalizeDirectorReferenceV45(portraitRaw))
        let paddedLandscape = try #require(await ReferenceImageNormalizer.normalizeDirectorReferenceV45(landscapeRaw))
        let paddedSquare = try #require(await ReferenceImageNormalizer.normalizeDirectorReferenceV45(squareRaw))

        let pDims = try #require(DataImageView.pixelDimensions(from: paddedPortrait))
        let lDims = try #require(DataImageView.pixelDimensions(from: paddedLandscape))
        let sDims = try #require(DataImageView.pixelDimensions(from: paddedSquare))
        #expect(pDims.width == 1_024 && pDims.height == 1_536)
        #expect(lDims.width == 1_536 && lDims.height == 1_024)
        #expect(sDims.width == 1_472 && sDims.height == 1_472)

        // 非 64 倍数源图重采样至目标像素尺寸；尺寸已一致时原样返回
        let resized = try #require(
            await ReferenceImageNormalizer.resizeImageToExactDimensions(portraitRaw, width: 512, height: 768)
        )
        let resizedDims = try #require(DataImageView.pixelDimensions(from: resized))
        #expect(resizedDims.width == 512 && resizedDims.height == 768)

        let unchanged = try #require(
            await ReferenceImageNormalizer.resizeImageToExactDimensions(portraitRaw, width: 200, height: 400)
        )
        #expect(unchanged == portraitRaw)
    }

    @Test("V4.5 下超分自动切换为 V5 模型并透传 blur_sigma，Director 透传表情补充词与气泡保留")
    func upscaleMapsToV5AndDirectorToolPassesEmotionPromptAndKeepBubbles() async throws {
        let fakePNG = try makeSolidPNG(width: 832, height: 1_216)
        let capturedRequests = Mutex<[URLRequest]>([])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let isSubscription = url.path().localizedStandardContains("subscription")
            if !isSubscription {
                capturedRequests.withLock { $0.append(request) }
            }
            let status = isSubscription ? 404 : 200
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.selectModel(.v45Full)
        model.acceptProducedImages(
            [GeneratedImage(data: fakePNG, index: 0, format: .png)],
            usedParams: model.params
        )

        model.upscaleSelectedImage(declaredBlurSigma: 0.35)
        for _ in 0..<60 {
            if !model.phase.isGenerating, capturedRequests.withLock({ $0.count }) >= 1 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let upscaleBody = try #require(capturedRequests.withLock { $0.last?.httpBody })
        let decodedUpscale = try JSONDecoder().decode(UpscaleRequest.self, from: upscaleBody)
        #expect(decodedUpscale.model == .v5Full)
        #expect(decodedUpscale.declaredBlurSigma == 0.35)

        model.runDirectorTool(
            kind: .emotion,
            emotion: .smug,
            emotionPrompt: "blushing, smirk",
            colorizePrompt: "",
            defry: AugmentImageRequest.defry(fromEffectStrength: 4)
        )
        for _ in 0..<60 {
            if !model.phase.isGenerating, capturedRequests.withLock({ $0.count }) >= 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let emotionBody = try #require(capturedRequests.withLock { $0.last?.httpBody })
        let decodedEmotion = try JSONDecoder().decode(AugmentImageRequest.self, from: emotionBody)
        #expect(decodedEmotion.reqType == .emotion)
        #expect(decodedEmotion.prompt == "smug;;blushing, smirk")
        #expect(decodedEmotion.defry == 1)

        model.runDirectorTool(
            kind: .declutter,
            emotion: .neutral,
            colorizePrompt: "",
            defry: 0,
            keepBubbles: true
        )
        for _ in 0..<60 {
            if !model.phase.isGenerating, capturedRequests.withLock({ $0.count }) >= 3 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let declutterBody = try #require(capturedRequests.withLock { $0.last?.httpBody })
        let decodedDeclutter = try JSONDecoder().decode(AugmentImageRequest.self, from: declutterBody)
        #expect(decodedDeclutter.reqType == .declutterKeepBubbles)
    }

    @Test("宽高一键互换、V5 配额耗尽费用估算、cfg_rescale 激活态与图库三档质量词往返")
    func swapResolutionDimensionsAndV5DepletedQuotaAndSnapshotRoundTrip() async throws {
        let depletedJSON = Data(
            """
            {
              "tier": 3,
              "active": true,
              "expiresAt": 1999999999,
              "trainingStepsLeft": {"fixedTrainingStepsLeft": 10000, "purchasedTrainingSteps": 0},
              "usage": {"isNegative": true, "percent": 5, "timeUntilNextPercent": 900}
            }
            """.utf8
        )
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (depletedJSON, response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        await settings.refreshSubscription()

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.params.resolution = .normalPortrait
        model.swapResolutionDimensions()
        #expect(model.params.resolution == .normalLandscape)
        model.params.resolution = .custom(width: 768, height: 1_024)
        model.swapResolutionDimensions()
        #expect(model.params.resolution == .custom(width: 1_024, height: 768))

        #expect(!model.hasCustomSamplingParameters)
        model.params.cfgRescale = 0.25
        #expect(model.hasCustomSamplingParameters)

        model.selectModel(.v5Full)
        model.params.resolution = .normalPortrait
        model.params.steps = 28
        #expect(model.estimatedAnlas > 0)

        model.selectModel(.v45Full)
        #expect(model.estimatedAnlas == 0)

        // GalleryGenerationSnapshot 保留 V5 轻量质量词，且老快照缺省 qualityTagPreset 仍安全回退
        let v5LightParams = ImageGenerationParams(model: .v5Full, prompt: "1girl", qualityTagPreset: .light)
        let snapshot = GalleryGenerationSnapshot(params: v5LightParams)
        let decoded = try JSONDecoder().decode(
            GalleryGenerationSnapshot.self,
            from: JSONEncoder().encode(snapshot)
        )
        #expect(decoded.toImageGenerationParams(outputFormat: .png).qualityTagPreset == .light)

        // applyReferenceDraft 透传 colorCorrect 并按新图生图源图比例自动匹配分辨率
        let landscapePNG = try makeSolidPNG(width: 1_216, height: 832)
        var draft = ReferenceDraft()
        draft.mode = .img2img
        draft.img2imgSourceData = landscapePNG
        draft.img2imgColorCorrect = false
        model.applyReferenceDraft(draft)
        #expect(model.params.img2img?.colorCorrect == false)
        #expect(model.params.resolution == .normalLandscape)
    }

    @Test("V5 精准参考 97 档比例桶预处理：已匹配 PNG 原样透传，非匹配透明 PNG 等比裁切且保留 Alpha")
    func v5BucketNormalizationPreservesAlphaAndPassesThroughMatchingPNG() async throws {
        // 已精确匹配 832x1216 桶尺寸的 PNG 应原样字节透传
        let matchingPNG = try makeSolidPNG(width: 832, height: 1_216)
        let passedThrough = try #require(
            await ReferenceImageNormalizer.normalizeDirectorReferenceV5(matchingPNG)
        )
        #expect(passedThrough == matchingPNG)

        // 500x500 带透明背景 PNG 应规整为 1024x1024 并保留 Alpha 通道
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 500), format: format)
        let transparentPNG = renderer.pngData { context in
            UIColor.systemPink.withAlphaComponent(0.5).setFill()
            context.fill(CGRect(x: 100, y: 100, width: 300, height: 300))
        }

        let normalized = try #require(
            await ReferenceImageNormalizer.normalizeDirectorReferenceV5(transparentPNG)
        )
        let dims = try #require(DataImageView.pixelDimensions(from: normalized))
        #expect(dims.width == 1_024 && dims.height == 1_024)

        let source = try #require(CGImageSourceCreateWithData(normalized as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((props[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue == true)
    }

    @Test("V5 精准参考多图混搭、与图生图解耦共存、Medium 自动升级及 reference_images.zip 导出导入往返")
    func v5PreciseReferenceMultiSlotMixMediumAutoUpgradeAndZipRoundTrip() async throws {
        let pngA = try makeSolidPNG(width: 200, height: 200)
        let pngB = try makeSolidPNG(width: 240, height: 180)
        let settings = TestModelFactory.makeSettingsModel()
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.selectModel(.v5FullMedium)
        #expect(model.isMediumEffort == true)

        var draft = ReferenceDraft(mode: .character)
        draft.img2imgSourceData = pngB
        draft.img2imgStrength = 0.65
        draft.preciseItems = [
            PreciseReferenceItem(
                sourceImageData: pngA,
                filename: "hero.png",
                category: .character,
                prefersSameOutfit: true,
                strength: 2.0,
                isEnabled: true
            ),
            PreciseReferenceItem(
                sourceImageData: pngB,
                filename: "outfit.png",
                category: .costume,
                strength: -0.5,
                isEnabled: true
            ),
            PreciseReferenceItem(
                sourceImageData: pngA,
                filename: "disabled.png",
                category: .style,
                strength: 1.5,
                isEnabled: false
            ),
        ]
        model.applyReferenceDraft(draft)

        // V5 Full Medium 启用精准参考时自动升级为 V5 Full 通常模式，且保留图生图与 3 条参考
        #expect(model.selectedModel == .v5Full)
        #expect(model.hasActiveImg2Img == true)
        #expect(model.activeReferenceCount == 2)
        #expect(model.params.directorReferences.count == 3)
        #expect(model.params.directorReferences[0].kind == .characterMainOutfit)
        #expect(model.params.directorReferences[1].kind == .costume)
        #expect(model.params.directorReferences[1].strength == -0.5)
        #expect(model.params.directorReferences[2].isEnabled == false)

        // 导出官方 reference_images.zip 并重新导入至干净模型无损还原
        let entries = draft.preciseItems.enumerated().map { idx, item in
            item.toDocumentEntry(for: .v5Full, index: idx)
        }
        let exportedURL = try await PreciseReferenceDocumentShareItem.writeTemporaryExportFile(
            for: PreciseReferenceDocumentShareItem(entries: entries)
        )
        defer { try? FileManager.default.removeItem(at: exportedURL) }
        let archiveData = try Data(contentsOf: exportedURL)
        let decodedDoc = try PreciseReferenceDocument.decode(from: archiveData)

        let freshModel = TestModelFactory.makeGenerateModel(settings: settings)
        freshModel.selectModel(.v5Full)
        freshModel.importPreciseReferenceDocument(decodedDoc)
        #expect(freshModel.referenceDraft.preciseItems.count == 3)
        #expect(freshModel.referenceDraft.preciseItems[0].category == .character)
        #expect(freshModel.referenceDraft.preciseItems[0].prefersSameOutfit == true)
        #expect(freshModel.referenceDraft.preciseItems[1].category == .costume)
        #expect(freshModel.referenceDraft.preciseItems[1].strength == -0.5)
        #expect(freshModel.referenceDraft.preciseItems[2].isEnabled == false)
    }

    @Test("Focused Inpainting 裁切 1MP 对齐触发 Opus 免费，羽化回贴保持原图尺寸且选区内外像素精确")
    func focusedInpaintingCropUpscaleFeatherCompositeAndOpusFreeBudget() async throws {
        // 1600x2400 超大纯蓝原图
        let blueOriginal = try makeSolidPNG(width: 1_600, height: 2_400, color: .blue)
        let selection = CGRect(x: 0.25, y: 0.25, width: 0.30, height: 0.30)
        let plan = FocusedInpaintProcessor.makePlan(
            sourceWidth: 1_600,
            sourceHeight: 2_400,
            normalizedSelection: selection,
            minContextRatio: 0.25
        )

        // 目标尺寸须为 64 倍数且总像素 <= 1MP（Opus 订阅者在超大原图局部聚焦重绘享 0 Anlas）
        #expect(plan.targetWidth % 64 == 0 && plan.targetHeight % 64 == 0)
        #expect(plan.targetPixels <= FocusedInpaintPlan.maxTargetPixels)
        let focusedParams = ImageGenerationParams(
            model: .v5Full,
            prompt: "detailed eyes",
            resolution: .custom(width: plan.targetWidth, height: plan.targetHeight),
            steps: 28,
            sampleCount: 1,
            img2img: Img2ImgParameters(sourceImageData: Data([0x01]), maskData: Data([0x02]), strength: 0.7)
        )
        #expect(AnlasCalculator.estimateCost(for: focusedParams, isOpus: true) == 0)

        // 空笔触整框重绘准备裁切源图与黑白蒙版
        let prepared = try #require(
            await FocusedInpaintProcessor.prepareCropAndMask(
                sourceImageData: blueOriginal,
                maskState: InpaintMaskState(),
                plan: plan
            )
        )
        let cropDims = try #require(DataImageView.pixelDimensions(from: prepared.croppedSourcePNG))
        let maskDims = try #require(DataImageView.pixelDimensions(from: prepared.maskPNG))
        #expect(cropDims == (plan.targetWidth, plan.targetHeight))
        #expect(maskDims == (plan.targetWidth, plan.targetHeight))

        // 模拟服务端返回纯红高清局部图并无缝回贴回 1600x2400 原图
        let redPatch = try makeSolidPNG(width: plan.targetWidth, height: plan.targetHeight, color: .red)
        let composited = try #require(
            await FocusedInpaintProcessor.compositeResult(
                inpaintedCropData: redPatch,
                ontoOriginal: blueOriginal,
                plan: plan,
                maskPNGData: prepared.maskPNG
            )
        )
        let finalDims = try #require(DataImageView.pixelDimensions(from: composited))
        #expect(finalDims == (1_600, 2_400))

        // 验证选区中心（40%, 40% -> 640, 960）变为红色，选区外左上角（20, 20）仍为原图蓝色
        let centerRGBA = try samplePixelRGBA(from: composited, x: 640, y: 960)
        let cornerRGBA = try samplePixelRGBA(from: composited, x: 20, y: 20)
        #expect(centerRGBA.r > 200 && centerRGBA.b < 60)
        #expect(cornerRGBA.b > 180 && cornerRGBA.r < 60)
    }

    @Test("InpaintMaskState 支持反选蒙版渲染与清空复位")
    func inpaintMaskInversionAndClearReset() throws {
        var mask = InpaintMaskState()
        #expect(!mask.hasPaintedRegion)
        mask.toggleInverted()
        #expect(mask.isInverted)
        #expect(mask.hasPaintedRegion)
        let invertedPNG = try #require(mask.renderMaskPNG(width: 128, height: 128))
        let center = try samplePixelRGBA(from: invertedPNG, x: 64, y: 64)
        #expect(center.r > 240)

        mask.clear()
        #expect(!mask.isInverted)
        #expect(!mask.hasPaintedRegion)
    }

    @Test("Enhance V5 Max 与生成变体完整编排请求参数并落盘")
    func enhanceMaxEnhanceAndVariationsRequestOrchestration() async throws {
        let fakePNG = try makeSolidPNG(width: 832, height: 1_216)
        let capturedBodies = Mutex<[Data]>([])
        let http = GenerateStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            let isSubscription = url.path().localizedStandardContains("subscription")
            if !isSubscription, let body = request.httpBody {
                capturedBodies.withLock { $0.append(body) }
            }
            let status = isSubscription ? 404 : 200
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            )
            return (fakePNG, response)
        }
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let suiteName = "NovelNativeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http, userDefaults: defaults)
        settings.load()
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.selectModel(.v5Full)
        model.positivePrompt = "1girl, sunset"
        model.acceptProducedImages(
            [GeneratedImage(data: fakePNG, index: 0, format: .png)],
            usedParams: model.params
        )

        model.runEnhanceForSelectedImage(
            promptOverride: "1girl, golden sunset, detailed hair",
            strength: EnhanceMagnitude.level3.strength,
            noise: EnhanceMagnitude.level3.noise,
            colorCorrect: true,
            scaleOption: .v5MaxEnhance,
            declaredBlurSigma: 0.40
        )
        for _ in 0..<80 {
            if !model.phase.isGenerating, capturedBodies.withLock({ $0.count }) >= 1 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let maxBody = try #require(capturedBodies.withLock { $0.first })
        let maxJSON = try #require(JSONSerialization.jsonObject(with: maxBody) as? [String: Any])
        let maxParams = try #require(maxJSON["parameters"] as? [String: Any])
        #expect(maxJSON["action"] as? String == "img2img")
        #expect(maxParams["upscaled_enhance"] as? Bool == true)
        #expect((maxParams["upscale"] as? [String: Any])?["declared_blur_sigma"] as? Double == 0.40)
        #expect(maxParams["width"] as? Int == 832 && maxParams["height"] as? Int == 1_216)

        model.generateVariationsForSelectedImage()
        for _ in 0..<80 {
            if !model.phase.isGenerating, capturedBodies.withLock({ $0.count }) >= 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let varBody = try #require(capturedBodies.withLock { $0.last })
        let varJSON = try #require(JSONSerialization.jsonObject(with: varBody) as? [String: Any])
        let varParams = try #require(varJSON["parameters"] as? [String: Any])
        #expect(varJSON["action"] as? String == "img2img")
        #expect(varParams["strength"] as? Double == 0.70)
        #expect(varParams["upscaled_enhance"] == nil)
    }

    private func samplePixelRGBA(
        from imageData: Data,
        x: Int,
        y: Int
    ) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let source = try #require(CGImageSourceCreateWithData(imageData as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let width = cgImage.width
        let height = cgImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        #expect(ok)
        let offset = (y * width + x) * 4
        return (rgba[offset], rgba[offset + 1], rgba[offset + 2], rgba[offset + 3])
    }

    private func makeSolidPNG(width: Int, height: Int, color: UIColor = .systemTeal) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let data = renderer.pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return try #require(data.isEmpty ? nil : data)
    }
}

private nonisolated final class GenerateStubLLMService: LLMService, Sendable {
    let output: String
    let gate: AsyncRequestGate?
    private let capturedProfile = Mutex<LLMProfile?>(nil)
    private let capturedSystemPrompt = Mutex<String?>(nil)
    private let capturedInstruction = Mutex<String?>(nil)

    init(output: String, gate: AsyncRequestGate? = nil) {
        self.output = output
        self.gate = gate
    }

    var lastCapturedProfile: LLMProfile? {
        capturedProfile.withLock { $0 }
    }

    var lastCapturedSystemPrompt: String? {
        capturedSystemPrompt.withLock { $0 }
    }

    var lastCapturedInstruction: String? {
        capturedInstruction.withLock { $0 }
    }

    func fetchModels(profile: LLMProfile, apiKey: String) async throws(LLMError) -> [String] {
        [profile.modelID]
    }

    func testConnection(profile: LLMProfile, apiKey: String) async throws(LLMError) -> TimeInterval {
        0.05
    }

    func transformPrompt(
        _ prompt: String,
        action: LLMPromptAction,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedProfile.withLock { $0 = profile }
        capturedSystemPrompt.withLock { $0 = action.defaultSystemPrompt(isNegative: isNegative) }
        if let gate {
            do {
                try await gate.waitForRelease()
            } catch {
                throw .cancelled
            }
        }
        return output
    }

    func transformPrompt(
        _ prompt: String,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedProfile.withLock { $0 = profile }
        capturedSystemPrompt.withLock { $0 = systemPrompt }
        if let gate {
            do {
                try await gate.waitForRelease()
            } catch {
                throw .cancelled
            }
        }
        return output
    }

    func transformPromptWithCustomInstruction(
        _ prompt: String,
        instruction: String,
        isNegative: Bool,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedProfile.withLock { $0 = profile }
        capturedInstruction.withLock { $0 = instruction }
        if let gate {
            do {
                try await gate.waitForRelease()
            } catch {
                throw .cancelled
            }
        }
        return output
    }

    func reversePrompt(
        from image: LLMImageInput,
        systemPrompt: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        capturedProfile.withLock { $0 = profile }
        capturedSystemPrompt.withLock { $0 = systemPrompt }
        if let gate {
            do {
                try await gate.waitForRelease()
            } catch {
                throw .cancelled
            }
        }
        return output
    }

    func translateChineseToEnglish(
        _ text: String,
        profile: LLMProfile,
        apiKey: String
    ) async throws(LLMError) -> String {
        output
    }
}

private nonisolated struct GenerateStubTranslationEngine: PromptTranslationEngine {
    let kind: TranslationEngineKind
    let result: String

    func translateChineseToEnglish(_ text: String) async throws(TranslationError) -> String {
        result
    }
}

private struct GenerateStubDanbooruOnlineSource: DanbooruOnlineTagQuerying {
    var searchResults: [TagSuggestion] = []
    var relatedResults: [TagSuggestion] = []

    func searchTags(query: String, category: DanbooruTagCategory?, limit: Int) async -> [TagSuggestion] {
        Array(searchResults.prefix(limit))
    }

    func relatedTags(for tag: String, limit: Int) async -> [TagSuggestion] {
        Array(relatedResults.prefix(limit))
    }
}

private struct GenerateStubHTTPClient: HTTPClient {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

@MainActor
private final class BackgroundGuardRecorder {
    private var nextRawID = 1
    private(set) var beganNames: [String] = []
    private(set) var endedIDs: [UIBackgroundTaskIdentifier] = []
    private var latestExpiration: (@MainActor @Sendable () -> Void)?
    private(set) var guardInstance: BackgroundExecutionGuard?

    func makeGuard() -> BackgroundExecutionGuard {
        let instance = BackgroundExecutionGuard(
            beginHandler: { [weak self] name, expiration in
                guard let self else { return .invalid }
                let identifier = UIBackgroundTaskIdentifier(rawValue: self.nextRawID)
                self.nextRawID += 1
                self.beganNames.append(name)
                self.latestExpiration = expiration
                return identifier
            },
            endHandler: { [weak self] taskID in
                self?.endedIDs.append(taskID)
            }
        )
        self.guardInstance = instance
        return instance
    }

    func fireLatestExpiration() {
        latestExpiration?()
    }
}

private nonisolated final class AsyncRequestGate: @unchecked Sendable {
    private struct GateState {
        var entered = false
        var released = false
        var continuation: CheckedContinuation<Void, any Error>?
    }

    private let state = Mutex(GateState())

    var hasEntered: Bool {
        state.withLock { $0.entered }
    }

    func waitForRelease() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldResumeImmediately: Bool = state.withLock { current in
                    current.entered = true
                    if current.released || Task.isCancelled {
                        return true
                    }
                    current.continuation = continuation
                    return false
                }
                if shouldResumeImmediately {
                    if Task.isCancelled {
                        continuation.resume(throwing: URLError(.cancelled))
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            let pending = state.withLock { current -> CheckedContinuation<Void, any Error>? in
                let cont = current.continuation
                current.continuation = nil
                return cont
            }
            pending?.resume(throwing: URLError(.cancelled))
        }
    }

    func release() {
        let pending = state.withLock { current -> CheckedContinuation<Void, any Error>? in
            current.released = true
            let cont = current.continuation
            current.continuation = nil
            return cont
        }
        pending?.resume()
    }
}

nonisolated private final class LockedAuthRecorder: Sendable {
    private let state = Mutex<[String: String?]>([:])

    func record(host: String, authorization: String?) {
        state.withLock { $0[host] = authorization }
    }

    func snapshot() -> [String: String?] {
        state.withLock { $0 }
    }
}
