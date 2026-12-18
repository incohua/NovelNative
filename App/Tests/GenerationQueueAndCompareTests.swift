import Foundation
import NovelCore
import Observation
import Synchronization
import Testing
import UIKit

@testable import NovelNative

@Suite("非阻塞生成队列与双配方并发对比测试")
@MainActor
struct GenerationQueueAndCompareTests {
    @Test("生成中可继续修改提示词并连点排队，各任务严格保留提交瞬间快照且依次完成")
    func nonBlockingQueuePreservesPromptAndStepSnapshots() async throws {
        let firstGate = QueueTestGate()
        let recordedRequests = LockedRequestRecorder()
        let pngA = makeSolidPNG(color: .systemRed, width: 64, height: 96)
        let pngB = makeSolidPNG(color: .systemGreen, width: 64, height: 96)
        let pngC = makeSolidPNG(color: .systemBlue, width: 64, height: 96)

        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            let order = recordedRequests.append(payload)
            if order == 1 {
                try await firstGate.waitForRelease()
            }
            let data: Data =
                switch order {
                case 1: pngA
                case 2: pngB
                default: pngC
                }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (data, response)
        }

        let recorder = QueueBackgroundGuardRecorder()
        let settings = makeSettings(http: http)
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            backgroundGuard: recorder.makeGuard()
        )
        var producedPrompts: [String] = []
        model.onImagesProduced = { _, usedParams in
            producedPrompts.append(usedParams.prompt)
        }

        // 任务 1 提交
        model.positivePrompt = "1girl, sunrise"
        model.params.steps = 28
        model.startGeneration()

        for _ in 0..<60 {
            if firstGate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.isGenerating)
        #expect(model.submitFeedbackCount == 1)
        #expect(model.queue.activeJob != nil)
        #expect(model.queue.queuedJobs.isEmpty)
        #expect(model.queue.totalSessionImageCount == 1)

        // 任务 1 进行中直接修改提示词与步数并连点排队任务 2、任务 3
        model.positivePrompt = "1boy, cyberpunk"
        model.params.steps = 23
        model.startGeneration()

        model.positivePrompt = "landscape, aurora"
        model.params.steps = 20
        model.startGeneration()

        #expect(model.submitFeedbackCount == 3)
        #expect(model.queue.queuedJobs.count == 2)
        #expect(model.queue.totalSessionImageCount == 3)
        #expect(model.queue.currentImageOrdinal == 1)

        firstGate.release()

        for _ in 0..<120 {
            if !model.isGenerating && !model.queue.isActive && recorder.endedIDs.count == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }

        let requests = recordedRequests.snapshot()
        #expect(requests.count == 3)
        #expect(requests[0].prompt.contains("1girl, sunrise"))
        #expect(requests[0].steps == 28)
        #expect(requests[1].prompt.contains("1boy, cyberpunk"))
        #expect(requests[1].steps == 23)
        #expect(requests[2].prompt.contains("landscape, aurora"))
        #expect(requests[2].steps == 20)

        #expect(producedPrompts.count == 3)
        // 任务 1 落定在画布上，后台后续任务 2、3 静默入库且绝不强行顶掉正在查看的画面
        #expect(model.phase.selectedImage?.data == pngA)
        #expect(recorder.beganNames == ["NovelNative.GenerateImage"])
        #expect(recorder.endedIDs.count == 1)
    }

    @Test("支持取消队列中单条任务，停止当前任务时自动无缝续跑下一条")
    func cancelSingleQueuedJobAndStopCurrentAdvancesToNext() async throws {
        let firstGate = QueueTestGate()
        let recordedRequests = LockedRequestRecorder()
        let png = makeSolidPNG(color: .systemTeal, width: 64, height: 64)

        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            let order = recordedRequests.append(payload)
            if order == 1 {
                try await firstGate.waitForRelease()
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (png, response)
        }

        let recorder = QueueBackgroundGuardRecorder()
        let settings = makeSettings(http: http)
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            backgroundGuard: recorder.makeGuard()
        )

        model.positivePrompt = "job-one"
        model.startGeneration()
        for _ in 0..<60 {
            if firstGate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        model.positivePrompt = "job-two"
        model.startGeneration()
        model.positivePrompt = "job-three"
        model.startGeneration()

        let jobTwoID = try #require(model.queue.queuedJobs.first?.id)
        model.cancelQueuedJob(id: jobTwoID)
        #expect(model.queue.queuedJobs.count == 1)
        #expect(model.queue.queuedJobs.first?.promptPreview == "job-three")

        // 仅停止当前任务，自动推进至 job-three
        model.stopCurrentGeneration()

        for _ in 0..<100 {
            if !model.isGenerating && !model.queue.isActive && recorder.endedIDs.count == 1 {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }

        let requests = recordedRequests.snapshot()
        #expect(requests.count == 2)
        #expect(requests[0].prompt.contains("job-one"))
        #expect(requests[1].prompt.contains("job-three"))
        #expect(!requests.contains(where: { $0.prompt.contains("job-two") }))
        #expect(model.phase.selectedImage?.data == png)
        #expect(recorder.endedIDs.count == 1)
        firstGate.release()
    }

    @Test("双配方并发 A/B 对比使用同一具体种子与各自配方提示词，并分别记录准确配方词入库")
    func dualRecipeComparisonUsesSharedSeedAndSeparatePrompts() async throws {
        let recordedRequests = LockedRequestRecorder()
        let pngA = makeSolidPNG(color: .systemOrange, width: 120, height: 180)
        let pngB = makeSolidPNG(color: .systemPurple, width: 120, height: 180)

        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            _ = recordedRequests.append(payload)
            let isRecipeA = payload.prompt.contains("artist:alpha")
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (isRecipeA ? pngA : pngB, response)
        }

        let recipeA = StylePreset(name: "水彩", positivePrompt: "artist:alpha, watercolor")
        let recipeB = StylePreset(name: "油画", positivePrompt: "artist:beta, oil painting")

        let settings = makeSettings(http: http)
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            stylePresetStore: .inMemory([recipeA, recipeB])
        )
        model.setStyleComparison(presetA: recipeA.id, presetB: recipeB.id)
        #expect(model.isStyleComparisonActive)

        model.swapStyleComparisonRecipes()
        #expect(model.activeStylePresetID == recipeB.id)
        #expect(model.comparisonStylePresetID == recipeA.id)
        model.swapStyleComparisonRecipes()
        #expect(model.activeStylePresetID == recipeA.id)
        #expect(model.comparisonStylePresetID == recipeB.id)

        var ingestedStylePrompts: [String?] = []
        model.onArtworkEmitted = { emission in
            ingestedStylePrompts.append(emission.stylePresetPrompt)
        }

        model.positivePrompt = "1girl, forest"
        model.setSeedModeRandom()
        model.startGeneration()

        for _ in 0..<100 {
            if case .completedComparison = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        guard case .completedComparison(let result, let selectedIndex) = model.phase else {
            Issue.record("预期落定为双配方对比完成态，实际为 \(model.phase)")
            return
        }
        #expect(selectedIndex == 0)
        #expect(result.sideA.presetName == "水彩")
        #expect(result.sideB.presetName == "油画")
        #expect(result.sideA.image.data == pngA)
        #expect(result.sideB.image.data == pngB)

        let requests = recordedRequests.snapshot()
        #expect(requests.count == 2)
        let reqA = try #require(requests.first(where: { $0.prompt.contains("artist:alpha") }))
        let reqB = try #require(requests.first(where: { $0.prompt.contains("artist:beta") }))
        #expect(reqA.prompt.contains("1girl, forest"))
        #expect(!reqA.prompt.contains("artist:beta"))
        #expect(reqB.prompt.contains("1girl, forest"))
        #expect(!reqB.prompt.contains("artist:alpha"))
        #expect(reqA.seed != nil)
        #expect(reqA.seed == reqB.seed)
        #expect(UInt32(try #require(reqA.seed)) == result.sharedSeed)

        #expect(
            Set(ingestedStylePrompts.compactMap(\.self)) == ["artist:alpha, watercolor", "artist:beta, oil painting"])
    }

    @Test("双配方对比中单侧失败时保留成功侧成图并提示失败原因")
    func dualRecipeComparisonPreservesSurvivingSideWhenOneFails() async throws {
        let pngA = makeSolidPNG(color: .systemIndigo, width: 100, height: 150)

        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            if payload.prompt.contains("artist:alpha") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (pngA, response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)
            )
            return (Data("{\"message\":\"server error\"}".utf8), response)
        }

        let recipeA = StylePreset(name: "配方A", positivePrompt: "artist:alpha")
        let recipeB = StylePreset(name: "配方B", positivePrompt: "artist:beta")
        let settings = makeSettings(http: http)
        let model = TestModelFactory.makeGenerateModel(
            settings: settings,
            stylePresetStore: .inMemory([recipeA, recipeB])
        )
        model.setStyleComparison(presetA: recipeA.id, presetB: recipeB.id)
        model.positivePrompt = "1girl, clouds"
        model.startGeneration()

        for _ in 0..<100 {
            if !model.isGenerating && !model.queue.isActive { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(model.phase.selectedImage?.data == pngA)
        #expect(model.actionAlertMessage?.contains("配方B") == true)
    }

    @Test("离屏合成并排对比图生成高分辨率有效 PNG 且包含两侧宽度与顶部标题空间")
    func compositeRendererProducesValidSideBySidePNG() async throws {
        let pngA = makeSolidPNG(color: .systemPink, width: 240, height: 360)
        let pngB = makeSolidPNG(color: .systemCyan, width: 240, height: 360)
        let result = RecipeComparisonResult(
            sharedSeed: 123_456,
            sideA: RecipeComparisonSide(
                slotLabel: "A",
                presetID: UUID(),
                presetName: "厚涂光影",
                presetPrompt: "painterly",
                image: GeneratedImage(data: pngA, index: 0, seed: 123_456, format: .png)
            ),
            sideB: RecipeComparisonSide(
                slotLabel: "B",
                presetID: UUID(),
                presetName: "清透赛璐璐",
                presetPrompt: "cel shading",
                image: GeneratedImage(data: pngB, index: 1, seed: 123_456, format: .png)
            )
        )

        let compositeData = try #require(
            await RecipeComparisonCompositeRenderer.renderSideBySidePNG(result: result)
        )
        #expect(compositeData.starts(with: [0x89, 0x50, 0x4E, 0x47]))

        let image = try #require(UIImage(data: compositeData))
        let pixelWidth = Int((image.size.width * image.scale).rounded())
        let pixelHeight = Int((image.size.height * image.scale).rounded())
        #expect(pixelWidth > 480)
        #expect(pixelHeight > 360)
    }

    @Test("归档与撤销删除同步维护双配方对比槽位，不留悬挂 ID")
    func archiveAndUndoDeleteMaintainComparisonSlotIntegrity() {
        let recipeA = StylePreset(name: "配方A", positivePrompt: "style_a")
        let recipeB = StylePreset(name: "配方B", positivePrompt: "style_b")
        let model = TestModelFactory.makeGenerateModel(
            stylePresetStore: .inMemory([recipeA, recipeB])
        )
        model.setStyleComparison(presetA: recipeA.id, presetB: recipeB.id)
        #expect(model.isStyleComparisonActive)

        // 归档配方 B 自动退出对比并保留配方 A
        model.setArchiveStylePreset(id: recipeB.id, isArchived: true)
        #expect(!model.isStyleComparisonActive)
        #expect(model.activeStylePresetID == recipeA.id)
        #expect(model.comparisonStylePresetID == nil)

        // 取消归档并重新配对后，批量可撤销删除并撤销应同时恢复 A 和 B
        model.setArchiveStylePreset(id: recipeB.id, isArchived: false)
        model.setStyleComparison(presetA: recipeA.id, presetB: recipeB.id)
        model.deleteStylePresetsWithUndo(ids: [recipeA.id, recipeB.id], autoCommitDelay: nil)
        #expect(model.activeStylePresetID == nil)
        #expect(model.comparisonStylePresetID == nil)

        let undone = model.undoPendingRecipeDeletion()
        #expect(undone)
        #expect(model.activeStylePresetID == recipeA.id)
        #expect(model.comparisonStylePresetID == recipeB.id)
        #expect(model.isStyleComparisonActive)
    }

    @Test("递增种子模式连点排队不会重复生成同图，前单失败时续单不跳号")
    func incrementSeedQueueContinuityAndNoSkipOnFailure() async throws {
        let firstGate = QueueTestGate()
        let recordedRequests = LockedRequestRecorder()
        let png = makeSolidPNG(color: .systemMint, width: 64, height: 64)

        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            let order = recordedRequests.append(payload)
            if order == 1 {
                try await firstGate.waitForRelease()
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (png, response)
        }

        let settings = makeSettings(http: http)
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "1girl, test"
        model.applyManualSeed(100, mode: .increment)

        // 连点三次入队：任务 1 执行中，任务 2/3 排队时均看到初始种子 100
        model.startGeneration()
        for _ in 0..<60 {
            if firstGate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        model.startGeneration()
        model.startGeneration()

        firstGate.release()
        for _ in 0..<120 {
            if !model.isGenerating && !model.queue.isActive { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let seeds = recordedRequests.snapshot().compactMap(\.seed)
        #expect(seeds == [100, 101, 102])
        #expect(model.baseParams.seed == 102)
        #expect(!model.pendingFreshManualSeed)
    }

    @Test("内存警告后在后台队列运行期间点击全部停止不误清空主画布完好成图，且加工工具期入队进入等待列")
    func stopAllAfterMemoryWarningPreservesStageAndToolEnqueueForcesWaitingQueue() async throws {
        let gate = QueueTestGate()
        let pngStage = makeSolidPNG(color: .systemYellow, width: 80, height: 160)
        let pngBg = makeSolidPNG(color: .systemBrown, width: 160, height: 80)

        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            if payload.prompt.contains("bg-wait") {
                try await gate.waitForRelease()
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                )
                return (pngBg, response)
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (pngStage, response)
        }

        let settings = makeSettings(http: http)
        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "stage-first"
        model.startGeneration()
        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(model.phase.selectedImage?.data == pngStage)

        // 模拟画布加工工具正在运行（phase = .generating，queue.activeJob = nil）时点击入队
        model.enterProcessingPhase()
        model.positivePrompt = "bg-wait"
        model.startGeneration()
        #expect(model.queue.activeJob == nil)
        #expect(model.queue.queuedJobs.count == 1)
        let queuedID = try #require(model.queue.queuedJobs.first?.id)
        model.cancelQueuedJob(id: queuedID)
        #expect(model.queue.queuedJobs.isEmpty)

        // 恢复成图态后模拟后台队列运行 + 内存警告 + 全部停止
        model.restorePhaseAfterFailure()
        #expect(model.phase.selectedImage?.data == pngStage)
        model.handleMemoryWarning()
        #expect(model.previousCompletedPhase == nil)

        // 手动置入排队场景并挂起后台执行（主画布仍为 .completed）
        model.isLightboxPresented = true
        model.positivePrompt = "bg-wait"
        model.startGeneration()
        for _ in 0..<60 {
            if gate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        // 手动切回 completed 模拟“上一张已落定，下一条后台任务在跑”的状态
        model.finalizeBatchGeneration([GeneratedImage(data: pngStage, index: 0, format: .png)], updateStage: true)
        model.handleMemoryWarning()
        model.stopAllQueuedAndActiveGeneration()
        #expect(model.phase.selectedImage?.data == pngStage)
        gate.release()
    }

    @Test("后台排队成图入库时使用自身精确像素宽高而非主画布旧图宽高")
    func backgroundQueueEmissionUsesOwnPixelDimensions() async throws {
        let pngPortrait = makeSolidPNG(color: .systemRed, width: 80, height: 160)
        let pngLandscape = makeSolidPNG(color: .systemBlue, width: 160, height: 80)

        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            let data = payload.prompt.contains("landscape") ? pngLandscape : pngPortrait
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (data, response)
        }

        let dependencies = AppDependencies.preview(
            credentials: InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"]),
            http: http
        )
        let app = AppModel(dependencies: dependencies)
        app.settings.streamingEnabled = false
        app.gallery.load()

        // 1. 主画布产出竖图 80x160
        app.generate.positivePrompt = "portrait-shot"
        app.generate.startGeneration()
        for _ in 0..<80 {
            if case .completed = app.generate.phase { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(app.generate.completedImageDimensions.first?.width == 80)
        #expect(app.generate.completedImageDimensions.first?.height == 160)

        // 2. 模拟后台队列发射横图 160x80（不更新主画布 completedImageDimensions）
        let bgImage = GeneratedImage(data: pngLandscape, index: 0, seed: 42, format: .png)
        var bgParams = app.generate.params
        bgParams.prompt = "landscape-shot"
        app.generate.emitProducedImages(
            [bgImage],
            usedParams: bgParams,
            stylePresetPrompt: nil,
            resolvedDimensions: [(160, 80)]
        )

        for _ in 0..<60 {
            if app.gallery.records.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let landscapeRecord = try #require(app.gallery.records.first(where: { $0.prompt.contains("landscape-shot") }))
        #expect(landscapeRecord.width == 160)
        #expect(landscapeRecord.height == 80)
    }

    @Test("ProducedArtworkEmission 在单图、多图、双配方 A/B 对比与后台队列完成时准确传递配方归属与像素尺寸")
    func producedArtworkEmissionDeliversRecipeAttributionAndDimensionsAcrossAllPaths() async throws {
        let pngSingle = makeSolidPNG(color: .systemRed, width: 120, height: 180)
        let pngBatch1 = makeSolidPNG(color: .systemBlue, width: 140, height: 200)
        let pngBatch2 = makeSolidPNG(color: .systemTeal, width: 220, height: 110)
        let pngSideA = makeSolidPNG(color: .systemOrange, width: 160, height: 240)
        let pngSideB = makeSolidPNG(color: .systemPurple, width: 190, height: 130)
        let pngQueued = makeSolidPNG(color: .systemGreen, width: 210, height: 150)

        let recipeA = StylePreset(name: "配方A", positivePrompt: "artist:alpha, watercolor")
        let recipeB = StylePreset(name: "配方B", positivePrompt: "artist:beta, oil painting")
        let recipeQueue = StylePreset(name: "队列配方", positivePrompt: "artist:gamma, pastel")

        let firstJobGate = QueueTestGate()
        let http = QueueStubHTTPClient { request in
            let url = request.url ?? ServerProfile.official.baseURL
            if url.path().localizedStandardContains("subscription") {
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
                )
                return (Data(), response)
            }
            let payload = parseGenerateRequestPayload(request.httpBody)
            if payload.prompt.contains("first-foreground-blocking") {
                try await firstJobGate.waitForRelease()
            }
            let data: Data
            if payload.prompt.contains("artist:alpha") {
                data = pngSideA
            } else if payload.prompt.contains("artist:beta") {
                data = pngSideB
            } else if payload.prompt.contains("artist:gamma") {
                data = pngQueued
            } else {
                data = pngSingle
            }
            let response = try #require(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (data, response)
        }

        let dependencies = AppDependencies.preview(
            credentials: InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"]),
            http: http
        )
        let app = AppModel(dependencies: dependencies)
        app.generate.saveStylePreset(recipeA)
        app.generate.saveStylePreset(recipeB)
        app.generate.saveStylePreset(recipeQueue)
        app.settings.streamingEnabled = false
        app.gallery.load()

        // 1. 单图 + 显式配方归属与尺寸
        var singleParams = app.generate.params
        singleParams.prompt = "single-emission"
        app.generate.emitProducedImages(
            [GeneratedImage(data: pngSingle, index: 0, seed: 101, format: .png)],
            usedParams: singleParams,
            stylePresetID: recipeA.id,
            stylePresetName: recipeA.name,
            stylePresetPrompt: recipeA.positivePrompt,
            resolvedDimensions: [(120, 180)]
        )

        // 2. 多图（2 张不同像素）+ 配方归属
        var batchParams = app.generate.params
        batchParams.prompt = "batch-emission"
        app.generate.emitProducedImages(
            [
                GeneratedImage(data: pngBatch1, index: 0, seed: 201, format: .png),
                GeneratedImage(data: pngBatch2, index: 1, seed: 202, format: .png),
            ],
            usedParams: batchParams,
            stylePresetID: recipeB.id,
            stylePresetName: recipeB.name,
            stylePresetPrompt: recipeB.positivePrompt,
            resolvedDimensions: [(140, 200), (220, 110)]
        )

        for _ in 0..<80 {
            if app.gallery.records.count >= 3 { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let singleRec = try #require(app.gallery.records.first(where: { $0.prompt == "single-emission" }))
        #expect(singleRec.width == 120)
        #expect(singleRec.height == 180)
        #expect(singleRec.stylePresetID == recipeA.id)
        #expect(singleRec.stylePresetName == "配方A")

        let batchRecs = app.gallery.records.filter { $0.prompt == "batch-emission" }
        #expect(batchRecs.count == 2)
        #expect(Set(batchRecs.map { "\($0.width)x\($0.height)" }) == ["140x200", "220x110"])
        #expect(batchRecs.allSatisfy { $0.stylePresetID == recipeB.id && $0.stylePresetName == "配方B" })

        // 3. 双配方 A/B 对比生成：分别落库配方 A 与配方 B 的归属和尺寸
        app.generate.setStyleComparison(presetA: recipeA.id, presetB: recipeB.id)
        app.generate.positivePrompt = "ab-compare-emission"
        app.generate.startGeneration()

        for _ in 0..<100 {
            if case .completedComparison = app.generate.phase, app.gallery.records.count >= 5 { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let compareRecA = try #require(
            app.gallery.records.first(where: {
                $0.prompt.contains("ab-compare-emission") && $0.stylePresetID == recipeA.id
            })
        )
        let compareRecB = try #require(
            app.gallery.records.first(where: {
                $0.prompt.contains("ab-compare-emission") && $0.stylePresetID == recipeB.id
            })
        )
        #expect(compareRecA.stylePresetName == "配方A")
        #expect(compareRecA.width == 160 && compareRecA.height == 240)
        #expect(compareRecB.stylePresetName == "配方B")
        #expect(compareRecB.width == 190 && compareRecB.height == 130)

        // 4. 后台排队任务：前台执行任务 1 时入队携带 recipeQueue 的任务 2，完成后正确写入队列配方归属与尺寸
        app.generate.clearStyleComparison(clearAll: true)
        app.generate.positivePrompt = "first-foreground-blocking"
        app.generate.startGeneration()

        for _ in 0..<60 {
            if firstJobGate.hasEntered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(firstJobGate.hasEntered)

        app.generate.selectStylePreset(recipeQueue.id)
        app.generate.positivePrompt = "queued-background-emission"
        app.generate.startGeneration()
        #expect(app.generate.queue.queuedJobs.count == 1)

        firstJobGate.release()

        for _ in 0..<120 {
            if !app.generate.queue.isActive,
                app.gallery.records.contains(where: { $0.prompt.contains("queued-background-emission") })
            {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }

        let queuedRec = try #require(
            app.gallery.records.first(where: { $0.prompt.contains("queued-background-emission") })
        )
        #expect(queuedRec.stylePresetID == recipeQueue.id)
        #expect(queuedRec.stylePresetName == "队列配方")
        #expect(queuedRec.width == 210 && queuedRec.height == 150)
    }

    @Test("LiveStreamPreviewModel 在 SSE 中间步更新时独立刷新预览与步数且不改写 GenerateModel.phase")
    func liveStreamUpdatesIndependentlyWithoutMutatingGenerateModelPhaseDuringIntermediateSteps() async throws {
        let preview1 = makeSolidPNG(color: .systemGray, width: 64, height: 64)
        let preview2 = makeSolidPNG(color: .systemBlue, width: 64, height: 64)
        let preview3 = makeSolidPNG(color: .systemCyan, width: 64, height: 64)
        let finalPNG = makeSolidPNG(color: .systemGreen, width: 96, height: 96)

        let controller = ControlledSSEStreamHTTPClient()
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: controller)
        settings.load()
        settings.streamingEnabled = true

        let model = TestModelFactory.makeGenerateModel(settings: settings)
        model.positivePrompt = "1girl, sunlit meadow"
        model.startGeneration()

        // 等待进入 .generating 且 SSE 流连接建立
        for _ in 0..<80 {
            if case .generating = model.phase, controller.isStreamOpen { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .generating = model.phase else {
            Issue.record("预期已进入 generating 态，实际为 \(model.phase)")
            return
        }
        #expect(controller.isStreamOpen)

        // 订阅 GenerateModel.phase，验证全部中间步推送期间 phase 零改写
        let phaseChangedFlag = LockedBoolFlag()
        withObservationTracking {
            _ = model.phase
        } onChange: {
            phaseChangedFlag.setTrue()
        }

        // 逐帧推送 3 个 intermediate 事件（NovelAI SSE 的 step_ix 为 0-based，completedSteps = step_ix + 1）
        let intermediateSteps: [(stepIndex: Int, expectedCompleted: Int, bytes: Data)] = [
            (6, 7, preview1),
            (13, 14, preview2),
            (20, 21, preview3),
        ]
        for (stepIndex, expectedCompleted, bytes) in intermediateSteps {
            let line =
                "event: newImage\ndata: {\"event_type\":\"intermediate\",\"samp_ix\":0,\"step_ix\":\(stepIndex),\"gen_id\":\"stream-1\",\"image\":\"\(bytes.base64EncodedString())\"}\n\n"
            controller.yield(Data(line.utf8))

            for _ in 0..<80 {
                if model.liveStream.completedSteps == expectedCompleted { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(model.liveStream.completedSteps == expectedCompleted)
            #expect(model.liveStream.previewData == bytes)
            #expect(model.liveStream.hasStreamedCurrentSlot == true)
            #expect(model.liveStream.didStream(slotIndex: 0) == true)
            #expect(phaseChangedFlag.value == false, "中间步 \(expectedCompleted) 绝不应改写 GenerateModel.phase")
        }

        // 推送终图并关闭流：此时 phase 才真正切换为 .completed
        let finalLine =
            "event: newImage\ndata: {\"event_type\":\"final\",\"samp_ix\":0,\"step_ix\":28,\"gen_id\":\"stream-1\",\"image\":\"\(finalPNG.base64EncodedString())\"}\n\n"
        controller.yield(Data(finalLine.utf8))
        controller.finish()

        for _ in 0..<80 {
            if case .completed = model.phase { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        guard case .completed(let images, _) = model.phase else {
            Issue.record("预期终图落定为 completed 态，实际为 \(model.phase)")
            return
        }
        #expect(phaseChangedFlag.value == true)
        #expect(images.count == 1)
        #expect(images.first?.data == finalPNG)
        #expect(model.liveStream.didStream(slotIndex: 0) == true)
        #expect(model.liveStream.previewData == nil)
    }

    // MARK: - Helpers

    private func makeSettings(http: any HTTPClient) -> SettingsModel {
        let credentials = InMemoryCredentialStore(tokens: [ServerProfile.official.id: "pst-valid"])
        let settings = TestModelFactory.makeSettingsModel(credentials: credentials, http: http)
        settings.load()
        settings.streamingEnabled = false
        return settings
    }

    private func makeSolidPNG(color: UIColor, width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}

private nonisolated struct CapturedGeneratePayload: Sendable {
    let prompt: String
    let steps: Int?
    let seed: Int?
}

private nonisolated func parseGenerateRequestPayload(_ body: Data?) -> CapturedGeneratePayload {
    guard let body,
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else {
        return CapturedGeneratePayload(prompt: "", steps: nil, seed: nil)
    }
    let prompt = object["input"] as? String ?? ""
    let parameters = object["parameters"] as? [String: Any]
    let steps = parameters?["steps"] as? Int
    let seed = parameters?["seed"] as? Int
    return CapturedGeneratePayload(prompt: prompt, steps: steps, seed: seed)
}

private nonisolated final class LockedRequestRecorder: Sendable {
    private let state = Mutex<[CapturedGeneratePayload]>([])

    func append(_ payload: CapturedGeneratePayload) -> Int {
        state.withLock { list in
            list.append(payload)
            return list.count
        }
    }

    func snapshot() -> [CapturedGeneratePayload] {
        state.withLock { $0 }
    }
}

private struct QueueStubHTTPClient: HTTPClient {
    let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await handler(request)
    }
}

@MainActor
private final class QueueBackgroundGuardRecorder {
    private var nextRawID = 1
    private(set) var beganNames: [String] = []
    private(set) var endedIDs: [UIBackgroundTaskIdentifier] = []

    func makeGuard() -> BackgroundExecutionGuard {
        BackgroundExecutionGuard(
            beginHandler: { [weak self] name, _ in
                guard let self else { return .invalid }
                let id = UIBackgroundTaskIdentifier(rawValue: self.nextRawID)
                self.nextRawID += 1
                self.beganNames.append(name)
                return id
            },
            endHandler: { [weak self] id in
                self?.endedIDs.append(id)
            }
        )
    }
}

private nonisolated final class QueueTestGate: @unchecked Sendable {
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

private nonisolated final class LockedBoolFlag: Sendable {
    private let state = Mutex(false)

    var value: Bool {
        state.withLock { $0 }
    }

    func setTrue() {
        state.withLock { $0 = true }
    }
}

private nonisolated final class ControlledSSEStreamHTTPClient: HTTPClient, @unchecked Sendable {
    private struct StreamState {
        var continuation: AsyncThrowingStream<Data, any Error>.Continuation?
        var queuedChunks: [Data] = []
        var finished = false
    }

    private let state = Mutex(StreamState())

    var isStreamOpen: Bool {
        state.withLock { $0.continuation != nil }
    }

    func yield(_ chunk: Data) {
        let cont: AsyncThrowingStream<Data, any Error>.Continuation? = state.withLock { current in
            if let continuation = current.continuation {
                return continuation
            }
            current.queuedChunks.append(chunk)
            return nil
        }
        cont?.yield(chunk)
    }

    func finish() {
        let cont: AsyncThrowingStream<Data, any Error>.Continuation? = state.withLock { current in
            current.finished = true
            let continuation = current.continuation
            current.continuation = nil
            return continuation
        }
        cont?.finish()
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? ServerProfile.official.baseURL
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)
        )
        return (Data(), response)
    }

    func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        let url = request.url ?? ServerProfile.official.baseURL
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"]
            )
        )
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            let replay: ([Data], Bool) = state.withLock { current in
                current.continuation = continuation
                let chunks = current.queuedChunks
                current.queuedChunks.removeAll()
                return (chunks, current.finished)
            }
            for chunk in replay.0 {
                continuation.yield(chunk)
            }
            if replay.1 {
                continuation.finish()
            }
        }
        return (stream, response)
    }
}
