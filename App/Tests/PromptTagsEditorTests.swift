import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct PromptTagsEditorTests {
    @Test("PromptTagHelper 整理提示词时保留 /*...*/ 禁用包裹并清洗内部标签")
    func formatPromptPreservesDisabledWrappers() {
        let formatted = PromptTagHelper.formatPrompt(
            "/*silver_hair*/, 1girl, /*1.2::blue_eyes, long_hair::*/, /*masterpiece*/"
        )
        #expect(formatted == "1girl, /*silver hair*/, /*1.2::blue eyes, long hair::*/, /*masterpiece*/")
    }

    @Test("PromptTagHelper 合并配方提示词时自动剥离主提示词与配方中的禁用标签")
    func mergePromptsStripsDisabledTags() {
        let merged = PromptTagHelper.mergePrompts(
            "1girl, /*serafuku*/, silver hair",
            with: "/*old style*/, watercolor, silver hair"
        )
        #expect(merged == "1girl, silver hair, watercolor")
    }

    @Test("PromptTagHelper 提取共现预测前序词条时跳过已禁用标签")
    func completedLeadingTokensSkipsDisabledTags() {
        let leading = PromptTagHelper.completedLeadingTokens(
            in: "1girl, /*serafuku*/, 1.2::silver hair::, "
        )
        #expect(leading == ["1girl", "1.2::silver hair::"])
    }

    @Test("GenerateModel 扩展支持正负向分段临时禁用与拖拽重排")
    func generateModelToggleDisabledAndMove() {
        let model = TestModelFactory.makeGenerateModel()
        model.activePromptSegment = .positive
        model.positivePrompt = "1girl, 1.2::silver hair::, serafuku"

        model.toggleActivePromptTagDisabled(at: 1)
        #expect(model.positivePrompt == "1girl, /*1.2::silver hair::*/, serafuku")

        model.moveActivePromptTag(from: 1, to: 2)
        #expect(model.positivePrompt == "1girl, serafuku, /*1.2::silver hair::*/")

        model.toggleActivePromptTagDisabled(at: 2)
        #expect(model.positivePrompt == "1girl, serafuku, 1.2::silver hair::")

        // 负向分段同样生效
        model.activePromptSegment = .negative
        model.negativePrompt = "lowres, blurry, watermark"
        model.toggleActivePromptTagDisabled(at: 0)
        #expect(model.negativePrompt == "/*lowres*/, blurry, watermark")
        model.moveActivePromptTag(from: 2, to: 0)
        #expect(model.negativePrompt == "watermark, /*lowres*/, blurry")

        // 越界与同位移动不改变原文
        model.moveActivePromptTag(from: 0, to: 0)
        model.moveActivePromptTag(from: 0, to: 9)
        model.toggleActivePromptTagDisabled(at: 9)
        #expect(model.negativePrompt == "watermark, /*lowres*/, blurry")
    }

    @Test("PromptTagListView 重排身份计算正确处理同名重复标签跨越时的 occurrence 边界")
    func reorderedIdentityHandlesDuplicateKeys() throws {
        let tokens = PromptTagParser.parse("1girl, 1.2::silver hair::, blue eyes, silver hair")
        let items = PromptTagListView.identify(tokens)

        // 把索引 1 的 silver hair (occ 0) 向后跨过索引 3 的 silver hair (occ 1) -> 新身份应变为 occ 1
        let movedForward = try #require(
            PromptTagListView.reorderedIdentity(in: items, movingFrom: 1, to: 3)
        )
        #expect(movedForward == IdentifiedPromptTag.ID(key: "silver hair", occurrence: 1))

        // 把索引 3 的 silver hair (occ 1) 向前跨过索引 1 的 silver hair (occ 0) -> 新身份应变为 occ 0
        let movedBackward = try #require(
            PromptTagListView.reorderedIdentity(in: items, movingFrom: 3, to: 1)
        )
        #expect(movedBackward == IdentifiedPromptTag.ID(key: "silver hair", occurrence: 0))

        // 未跨过同类项（索引 1 -> 索引 2）保持 occ 0
        let notCrossed = try #require(
            PromptTagListView.reorderedIdentity(in: items, movingFrom: 1, to: 2)
        )
        #expect(notCrossed == IdentifiedPromptTag.ID(key: "silver hair", occurrence: 0))
    }

    @Test("PromptTagListView 无障碍标签在禁用态播报「已临时禁用」")
    func tagListAccessibilityLabelIncludesDisabledState() {
        let disabledLabel = PromptTagListView.accessibilityLabel(
            for: "serafuku",
            translation: "水手服",
            badge: "1.2",
            isDisabled: true
        )
        let disabledText = String(localized: "已临时禁用")
        #expect(disabledLabel.contains("serafuku"))
        #expect(disabledLabel.contains("水手服"))
        #expect(disabledLabel.contains("1.2"))
        #expect(disabledLabel.contains(disabledText))

        let enabledLabel = PromptTagListView.accessibilityLabel(
            for: "serafuku",
            translation: "水手服",
            badge: nil,
            isDisabled: false
        )
        #expect(!enabledLabel.contains(disabledText))
    }

    @Test("联想胶囊无障碍保留翻译与引擎信息，本地词库不附加引擎名")
    func suggestionAccessibilityLabelPreservesTranslationMetadata() {
        for engine in TranslationEngineKind.allCases {
            #expect(!TranslationEngineLabels.title(for: engine).isEmpty)
            #expect(!TranslationEngineLabels.shortBadge(for: engine).isEmpty)
        }

        let translated = TagSuggestion(
            tag: "starry sky",
            englishTag: "starry sky",
            count: 0,
            localizedTranslation: "星空",
            source: .machineTranslation,
            translationEngine: .google
        )
        let translatedLabel = PromptTagSuggestionStripView.accessibilityLabel(for: translated)
        #expect(translatedLabel.contains("starry sky"))
        #expect(translatedLabel.contains("星空"))
        #expect(translatedLabel.contains(TranslationEngineLabels.title(for: .google)))

        let translatedWithoutEngine = TagSuggestion(
            tag: "starry sky",
            englishTag: "starry sky",
            count: 0,
            localizedTranslation: "星空",
            source: .machineTranslation
        )
        let fallbackLabel = PromptTagSuggestionStripView.accessibilityLabel(for: translatedWithoutEngine)
        #expect(fallbackLabel == "starry sky，星空，\(String(localized: "自动翻译"))")

        let catalog = TagSuggestion(
            tag: "silver hair",
            englishTag: "silver hair",
            count: 1000,
            localizedTranslation: "银发",
            source: .localCatalog
        )
        let catalogLabel = PromptTagSuggestionStripView.accessibilityLabel(for: catalog)
        #expect(catalogLabel == "silver hair，银发")
    }
}
