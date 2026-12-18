import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct GenerationParameterPersistenceTests {
    @Test("冷启动自动恢复上一次首页生成参数（含 23 步等手动修改值），不回默认值")
    func restoresLastModifiedParametersAcrossLaunches() {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let firstStore = GenerationParameterStore(userDefaults: defaults)
        let firstModel = TestModelFactory.makeGenerateModel(parameterStore: firstStore)

        // 模拟用户在首页手动修改多项参数（特别是将步数从默认 28 改为 23）
        firstModel.selectModel(.v5Full)
        firstModel.datasetMode = .furry
        firstModel.params.steps = 23
        firstModel.params.scale = 6.4
        firstModel.params.sampleCount = 3
        firstModel.params.sampler = .dpmpp2MSDE
        firstModel.params.cfgRescale = 0.25
        firstModel.params.resolution = .custom(width: 960, height: 1_280)
        firstModel.params.qualityTagPreset = .light
        firstModel.params.transparentBackground = true
        firstModel.params.autoTextRendering = false
        firstModel.params.ucPreset = .light

        // 冷启动创建全新 GenerateModel，共享同一持久化 UserDefaults
        let reloadedStore = GenerationParameterStore(userDefaults: defaults)
        let reloadedModel = TestModelFactory.makeGenerateModel(parameterStore: reloadedStore)

        #expect(reloadedModel.selectedModel == .v5Full)
        #expect(reloadedModel.datasetMode == .furry)
        #expect(reloadedModel.params.steps == 23)
        #expect(reloadedModel.params.scale == 6.4)
        #expect(reloadedModel.params.sampleCount == 3)
        #expect(reloadedModel.params.sampler == .dpmpp2MSDE)
        #expect(reloadedModel.params.cfgRescale == 0.25)
        #expect(reloadedModel.params.resolution == .custom(width: 960, height: 1_280))
        #expect(reloadedModel.params.qualityTagPreset == .light)
        #expect(reloadedModel.params.transparentBackground == true)
        #expect(reloadedModel.params.autoTextRendering == false)
        #expect(reloadedModel.params.ucPreset == .light)
        // 提示词与种子保持洁净初始态
        #expect(reloadedModel.positivePrompt.isEmpty)
        #expect(reloadedModel.seedMode == .random)
        #expect(reloadedModel.fixedSeed == nil)
    }

    @Test("执行重置参数后同步持久化默认值，下次启动不再回弹旧参数")
    func resetParametersPersistsDefaultState() {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let firstModel = TestModelFactory.makeGenerateModel(
            parameterStore: GenerationParameterStore(userDefaults: defaults)
        )
        firstModel.params.steps = 23
        firstModel.params.scale = 7.2
        firstModel.resetParameters()

        let reloadedModel = TestModelFactory.makeGenerateModel(
            parameterStore: GenerationParameterStore(userDefaults: defaults)
        )
        #expect(reloadedModel.params.steps == 28)
        #expect(reloadedModel.params.scale == 5.0)
        #expect(reloadedModel.selectedModel == .v45Full)
    }

    @Test("高频调参在防抖窗口内延迟落盘，flushPendingParameterPersistence 立即写入最新快照")
    func debouncedParameterPersistenceFlushesOnDemand() {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let store = GenerationParameterStore(userDefaults: defaults)
        let model = TestModelFactory.makeGenerateModel(
            parameterStore: store,
            parameterPersistDebounce: .milliseconds(300)
        )

        model.params.steps = 31
        model.params.scale = 6.8
        // 防抖窗口尚未到期时不应频繁写盘
        #expect(store.loadLastParameters() == nil)

        // 主动 flush（如退入后台）后立即落盘
        model.flushPendingParameterPersistence()
        let saved = store.loadLastParameters()
        #expect(saved?.steps == 31)
        #expect(saved?.scale == 6.8)
    }

    @Test("自定义参数预设支持另存、重复套用、重命名、覆盖更新、拖拽排序与删除，全程严格保序")
    func customParameterPresetsPreserveOrderAcrossOperations() throws {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let model = TestModelFactory.makeGenerateModel(
            parameterStore: GenerationParameterStore(userDefaults: defaults)
        )

        // 按固定顺序保存 3 个预设
        model.params.steps = 23
        model.params.scale = 5.0
        let presetA = try #require(model.saveCurrentParametersAsPreset(name: "23 步快图"))

        model.selectModel(.v5Full)
        model.params.steps = 28
        model.params.scale = 6.2
        model.params.resolution = .largeLandscape
        let presetB = try #require(model.saveCurrentParametersAsPreset(name: "V5 横图精修"))

        model.selectModel(.v45Full)
        model.params.steps = 32
        model.params.skipCfgAboveSigma = 19.0
        model.params.dynamicThresholding = true
        let presetC = try #require(model.saveCurrentParametersAsPreset(name: "V4.5 Variety+"))

        #expect(model.parameterPresets.map(\.name) == ["23 步快图", "V5 横图精修", "V4.5 Variety+"])
        #expect(model.matchingParameterPresetID == presetC.id)

        // 重命名与覆盖更新必须原地生效，不打乱既有顺序
        #expect(model.renameParameterPreset(id: presetB.id, to: "V5 宽画幅"))
        #expect(model.parameterPresets.map(\.name) == ["23 步快图", "V5 宽画幅", "V4.5 Variety+"])

        model.params.steps = 24
        #expect(model.matchingParameterPresetID == nil)
        #expect(model.overwriteParameterPresetWithCurrentParameters(id: presetA.id))
        #expect(model.parameterPresets.map(\.name) == ["23 步快图", "V5 宽画幅", "V4.5 Variety+"])
        #expect(model.parameterPresets[0].parameters.steps == 24)

        // 拖拽调序后顺序严格落盘并在重启后完整恢复
        model.moveParameterPresets(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(model.parameterPresets.map(\.name) == ["V4.5 Variety+", "23 步快图", "V5 宽画幅"])

        let reloaded = TestModelFactory.makeGenerateModel(
            parameterStore: GenerationParameterStore(userDefaults: defaults)
        )
        #expect(reloaded.parameterPresets.map(\.name) == ["V4.5 Variety+", "23 步快图", "V5 宽画幅"])

        // 重复套用中间预设，验证步数与模型精确切回
        #expect(reloaded.applyParameterPreset(id: presetB.id))
        #expect(reloaded.selectedModel == .v5Full)
        #expect(reloaded.params.steps == 28)
        #expect(reloaded.params.scale == 6.2)
        #expect(reloaded.params.resolution == .largeLandscape)
        #expect(reloaded.matchingParameterPresetID == presetB.id)

        // 删除后剩余顺序保持稳定
        reloaded.deleteParameterPreset(id: presetA.id)
        #expect(reloaded.parameterPresets.map(\.name) == ["V4.5 Variety+", "V5 宽画幅"])

        // 空白名称拒绝保存与重命名
        #expect(reloaded.saveCurrentParametersAsPreset(name: "   ") == nil)
        #expect(!reloaded.renameParameterPreset(id: presetB.id, to: " \n "))
    }

    @Test("套用自定义参数预设时不覆盖当前提示词、多角色、锁定种子与已激活画风配方")
    func applyingPresetPreservesPromptsSeedAndStyleRecipe() throws {
        let model = TestModelFactory.makeGenerateModel()
        model.params.steps = 23
        model.params.scale = 5.6
        model.params.resolution = .normalSquare
        let preset = try #require(model.saveCurrentParametersAsPreset(name: "方形 23 步"))

        // 切回其他参数并填入创作上下文
        model.params.steps = 28
        model.params.resolution = .normalPortrait
        model.positivePrompt = "1girl, silver hair, moonlit balcony"
        model.negativePrompt = "blurry, bad hands"
        model.params.characterPrompts = [
            CharacterPrompt(prompt: "blue eyes", center: PromptCoordinates(x: 0.5, y: 0.5))
        ]
        model.applyManualSeed(123_456, mode: .locked)
        let style = StylePreset(name: "厚涂", positivePrompt: "painterly")
        model.saveStylePreset(style, activate: true)

        #expect(model.applyParameterPreset(id: preset.id))
        #expect(model.params.steps == 23)
        #expect(model.params.scale == 5.6)
        #expect(model.params.resolution == .normalSquare)
        #expect(model.positivePrompt == "1girl, silver hair, moonlit balcony")
        #expect(model.negativePrompt == "blurry, bad hands")
        #expect(model.params.characterPrompts.count == 1)
        #expect(model.fixedSeed == 123_456)
        #expect(model.seedMode == .locked)
        #expect(model.activeStylePresetID == style.id)
    }

    @Test("预设列表 JSON 含单条损坏记录时逐条容错跳过并保持其余预设顺序")
    func parameterStoreSkipsCorruptedPresetEntries() throws {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let first = GenerationParameterPreset(
            name: "第一项",
            parameters: GenerationParameterSnapshot(steps: 23)
        )
        let second = GenerationParameterPreset(
            name: "第二项",
            parameters: GenerationParameterSnapshot(steps: 30)
        )
        let firstData = try JSONEncoder().encode(first)
        let secondData = try JSONEncoder().encode(second)
        let firstJSON = try #require(String(data: firstData, encoding: .utf8))
        let secondJSON = try #require(String(data: secondData, encoding: .utf8))
        let mixedPayload = "[\(firstJSON), {\"broken\": true}, \(secondJSON)]"
        defaults.set(Data(mixedPayload.utf8), forKey: "com.incohua.novelnative.generate.parameterPresets.v1")

        let store = GenerationParameterStore(userDefaults: defaults)
        let loaded = store.loadPresets()
        #expect(loaded.map(\.name) == ["第一项", "第二项"])
        #expect(loaded.map(\.parameters.steps) == [23, 30])
    }

    @Test("AppModel 组合根共享注入 UserDefaults 时跨冷启动自动恢复上次参数与预设")
    func appModelPersistsAndRestoresParametersEndToEnd() throws {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let firstApp = TestModelFactory.makeAppModel(userDefaults: defaults)
        firstApp.generate.params.steps = 23
        firstApp.generate.params.scale = 5.4
        let saved = try #require(firstApp.generate.saveCurrentParametersAsPreset(name: "日常 23 步"))

        let secondApp = TestModelFactory.makeAppModel(userDefaults: defaults)
        #expect(secondApp.generate.params.steps == 23)
        #expect(secondApp.generate.params.scale == 5.4)
        #expect(secondApp.generate.parameterPresets.map(\.id) == [saved.id])
        #expect(secondApp.generate.matchingParameterPresetID == saved.id)
    }

    @Test("参数预设独立保存与原地编辑完整保留平台默认质量词、负面词预设与 V5 开关，且自定义参数徽标同步感知")
    func standaloneParameterPresetEditorPreservesPlatformDefaultsAndCustomFlag() throws {
        let defaults = TestModelFactory.makeTestUserDefaults()
        let model = TestModelFactory.makeGenerateModel(
            parameterStore: GenerationParameterStore(userDefaults: defaults)
        )

        // 默认标准质量词与默认负面词时不视为自定义采样参数
        #expect(!model.hasCustomSamplingParameters)
        model.params.qualityTagPreset = .off
        #expect(model.hasCustomSamplingParameters)
        model.params.qualityTagPreset = .standard
        model.params.ucPreset = .none
        #expect(model.hasCustomSamplingParameters)
        model.params.ucPreset = .heavy
        #expect(!model.hasCustomSamplingParameters)

        // 独立新建预设（绑定关闭质量词 + 轻度负面词 + V5 透明背景 + 关闭自动引号渲染）
        var draftSnapshot = GenerationParameterSnapshot(
            model: .v5Full,
            datasetMode: .standard,
            scale: 5.5,
            steps: 26,
            sampleCount: 2,
            sampler: .eulerAncestral,
            cfgRescale: 0.15,
            noiseSchedule: .karras,
            resolution: .largePortrait,
            qualityTagPreset: .off,
            transparentBackground: true,
            autoTextRendering: false,
            ucPreset: .light
        )
        let created = try #require(
            model.saveParameterPreset(
                id: nil,
                name: "V5 透明无质量词",
                parameters: draftSnapshot,
                applyImmediately: false
            )
        )
        #expect(model.parameterPresets.count == 1)
        #expect(created.parameters.qualityTagPreset == .off)
        #expect(created.parameters.ucPreset == .light)
        #expect(created.parameters.transparentBackground == true)
        #expect(created.parameters.autoTextRendering == false)
        #expect(
            created.parameters.platformDefaultsSummaryText.contains(
                NovelParameterLabels.qualityTagPresetTitle(.off)
            )
        )
        #expect(
            created.parameters.platformDefaultsSummaryText.contains(
                NovelParameterLabels.ucPresetTitle(.light)
            )
        )
        #expect(
            created.parameters.menuSubtitleText.contains(
                NovelParameterLabels.qualityTagPresetTitle(.off)
            )
        )

        // 独立编辑同一预设并选择立即应用：原地更新且不产生重复预设
        draftSnapshot.qualityTagPreset = .light
        draftSnapshot.ucPreset = .none
        draftSnapshot.steps = 24
        let updated = try #require(
            model.saveParameterPreset(
                id: created.id,
                name: "V5 轻质量词无负面",
                parameters: draftSnapshot,
                applyImmediately: true
            )
        )
        #expect(updated.id == created.id)
        #expect(model.parameterPresets.count == 1)
        #expect(model.selectedModel == .v5Full)
        #expect(model.params.steps == 24)
        #expect(model.params.qualityTagPreset == .light)
        #expect(model.params.ucPreset == .none)
        #expect(model.params.transparentBackground == true)
        #expect(model.params.autoTextRendering == false)
        #expect(model.matchingParameterPresetID == created.id)

        // 重启后参数预设中的质量词与负面词预设完整还原
        let reloaded = TestModelFactory.makeGenerateModel(
            parameterStore: GenerationParameterStore(userDefaults: defaults)
        )
        let restored = try #require(reloaded.parameterPresets.first)
        #expect(restored.id == created.id)
        #expect(restored.name == "V5 轻质量词无负面")
        #expect(restored.parameters.qualityTagPreset == .light)
        #expect(restored.parameters.ucPreset == .none)
    }

    @Test("在非自定义画幅下保存参数预设时保持预设画幅，不误写为自定义像素")
    func savingPresetOnStandardResolutionPreservesStandardPreset() throws {
        let model = TestModelFactory.makeGenerateModel()
        #expect(model.selectedResolution == .normalPortrait)

        let saved = try #require(
            model.saveParameterPreset(
                id: nil,
                name: "标准竖图",
                parameters: model.currentParameterSnapshot,
                applyImmediately: true
            )
        )
        #expect(saved.parameters.resolution == .normalPortrait)
        #expect(model.selectedResolution == .normalPortrait)
    }
}
