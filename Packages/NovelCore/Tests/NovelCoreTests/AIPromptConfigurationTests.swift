import Foundation
import Testing

@testable import NovelCore

struct AIPromptConfigurationTests {
    @Test("四个内置场景各自拥有默认指令且单场景覆写互不干扰")
    func scenarioOverridesAreIndependent() {
        var config = AIPromptConfiguration()
        #expect(config.customizationCount == 0)

        for scenario in AIPromptScenario.allCases {
            #expect(!scenario.defaultSystemPrompt(isNegative: false).isEmpty)
            #expect(!config.isOverridden(scenario))
        }
        #expect(
            LLMPromptAction.generate.defaultSystemPrompt(isNegative: false)
                == AIPromptScenario.generate.defaultSystemPrompt(isNegative: false))
        #expect(
            LLMPromptAction.refine.defaultSystemPrompt(isNegative: true)
                == AIPromptScenario.refine.defaultSystemPrompt(isNegative: true))
        #expect(
            LLMPromptAction.simplify.defaultSystemPrompt(isNegative: false)
                == AIPromptScenario.simplify.defaultSystemPrompt(isNegative: false))

        config.setOverride("  Refine strictly into concise tags.  ", for: .refine)
        #expect(config.isOverridden(.refine))
        #expect(!config.isOverridden(.generate))
        #expect(!config.isOverridden(.simplify))
        #expect(!config.isOverridden(.img2Prompt))
        #expect(config.effectiveSystemPrompt(for: .refine) == "Refine strictly into concise tags.")
        #expect(config.effectiveSystemPrompt(for: .generate) == AIPromptScenario.generate.defaultSystemPrompt())
        #expect(config.customizationCount == 1)

        config.setOverride("   ", for: .refine)
        #expect(!config.isOverridden(.refine))
        #expect(config.customizationCount == 0)
    }

    @Test("AIPromptPreset 校验空名称与空指令并修剪空白")
    func presetValidation() throws {
        #expect(throws: LLMError.emptyPresetName) {
            _ = try AIPromptPreset.validated(name: "  ", kind: .textTransform, systemPrompt: "Do X")
        }
        #expect(throws: LLMError.emptySystemPrompt) {
            _ = try AIPromptPreset.validated(name: "画风增强", kind: .textTransform, systemPrompt: "\n  ")
        }

        let preset = try AIPromptPreset.validated(
            name: "  仅提取画风词  ",
            kind: .img2Prompt,
            systemPrompt: "  Extract art style tags only.  "
        )
        #expect(preset.name == "仅提取画风词")
        #expect(preset.kind == .img2Prompt)
        #expect(preset.systemPrompt == "Extract art style tags only.")
    }

    @Test("AIPromptConfiguration 解码容错忽略未知场景键并跳过损坏预设")
    func resilientDecodingIgnoresUnknownScenariosAndMalformedPresets() throws {
        let validID = UUID()
        let json = """
            {
              "schemaVersion": 1,
              "scenarioOverrides": {
                "refine": "Custom refine prompt",
                "futureScenario": "Should be ignored safely",
                "simplify": "   "
              },
              "presets": [
                {
                  "id": "\(validID.uuidString)",
                  "name": "厚涂增强",
                  "kind": "textTransform",
                  "systemPrompt": "Enhance painterly lighting tags.",
                  "updatedAt": 0
                },
                {
                  "id": "not-a-uuid",
                  "name": "损坏条目",
                  "kind": "unknownKind"
                }
              ],
              "hasMigratedLegacyProfilePrompts": true
            }
            """
        let decoded = try JSONDecoder().decode(AIPromptConfiguration.self, from: Data(json.utf8))
        #expect(decoded.isOverridden(.refine))
        #expect(!decoded.isOverridden(.simplify))
        #expect(decoded.presets.count == 1)
        #expect(decoded.presets.first?.id == validID)
        #expect(decoded.hasMigratedLegacyProfilePrompts)
    }

    @Test("UserDefaultsAIPromptStore 支持持久化读写并在损坏数据时安全降级")
    func userDefaultsPromptStoreRoundTripAndFallback() throws {
        let suiteName = "com.incohua.novelnative.tests.aiprompt.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsAIPromptStore(suiteName: suiteName, keyPrefix: "test.aiPrompt")

        let initial = try store.loadConfiguration()
        #expect(initial == AIPromptConfiguration())

        let textPreset = try AIPromptPreset.validated(
            name: "雨夜赛博",
            kind: .textTransform,
            systemPrompt: "Turn scene into rainy cyberpunk tags."
        )
        let visionPreset = try AIPromptPreset.validated(
            name: "仅构图与画风",
            kind: .img2Prompt,
            systemPrompt: "Output only composition and style Danbooru tags."
        )
        let saved = AIPromptConfiguration(
            scenarioOverrides: [.img2Prompt: "Custom vision tagger"],
            presets: [textPreset, visionPreset],
            hasMigratedLegacyProfilePrompts: true
        )
        try store.saveConfiguration(saved)

        let loaded = try store.loadConfiguration()
        #expect(loaded == saved)
        #expect(loaded.presets(for: .textTransform) == [textPreset])
        #expect(loaded.presets(for: .img2Prompt) == [visionPreset])

        UserDefaults(suiteName: suiteName)?.set(Data("corrupted".utf8), forKey: "test.aiPrompt.configuration")
        let fallback = try store.loadConfiguration()
        #expect(fallback == AIPromptConfiguration())
    }

    @Test("LLMProfileStore 视觉反推模型槽位持久化并在未指定或失效时回退主力模型")
    func visionProfileSlotPersistenceAndFallback() throws {
        let suiteName = "com.incohua.novelnative.tests.vision.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsLLMProfileStore(suiteName: suiteName, keyPrefix: "test.llm")
        let textProfile = LLMProfile(
            name: "DeepSeek",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let visionProfile = LLMProfile(
            name: "GPT-4o mini",
            baseURLString: "https://api.openai.com/v1",
            modelID: "gpt-4o-mini"
        )
        try store.saveProfiles([textProfile, visionProfile])
        store.setActiveProfileID(textProfile.id)

        // 未指定视觉模型时自动回退至主力激活模型
        #expect(store.visionProfileID() == nil)
        #expect(try store.resolvedVisionProfile()?.id == textProfile.id)

        // 指定视觉模型后独立生效
        store.setVisionProfileID(visionProfile.id)
        #expect(store.visionProfileID() == visionProfile.id)
        #expect(try store.resolvedVisionProfile()?.id == visionProfile.id)
        #expect(try store.activeProfile()?.id == textProfile.id)

        // 视觉模型被删除后自动安全回退主力模型
        try store.saveProfiles([textProfile])
        #expect(try store.resolvedVisionProfile()?.id == textProfile.id)

        // 显式清空视觉模型槽位
        store.setVisionProfileID(nil)
        #expect(store.visionProfileID() == nil)
    }

    @Test("InMemoryLLMProfileStore 支持视觉模型槽位读写与回退")
    func inMemoryProfileStoreVisionSlot() throws {
        let textProfile = LLMProfile(
            name: "Text",
            baseURLString: "https://api.deepseek.com/v1",
            modelID: "deepseek-chat"
        )
        let visionProfile = LLMProfile(
            name: "Vision",
            baseURLString: "https://api.openai.com/v1",
            modelID: "gpt-4o-mini"
        )
        let store = InMemoryLLMProfileStore(
            profiles: [textProfile, visionProfile],
            activeProfileID: textProfile.id,
            visionProfileID: visionProfile.id
        )
        #expect(store.visionProfileID() == visionProfile.id)
        #expect(try store.resolvedVisionProfile()?.id == visionProfile.id)

        store.setVisionProfileID(nil)
        #expect(try store.resolvedVisionProfile()?.id == textProfile.id)
    }
}
