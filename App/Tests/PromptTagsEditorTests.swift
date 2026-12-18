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

    @Test("PromptTagHelper 合并配方提示词时自动剥离主提示词与配方中的禁用标签并前置画风词")
    func mergePromptsStripsDisabledTags() {
        let merged = PromptTagHelper.mergePrompts(
            "1girl, /*serafuku*/, silver hair",
            with: "/*old style*/, watercolor, silver hair"
        )
        #expect(merged == "watercolor, 1girl, silver hair")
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

    @Test("GenerateModel 与 StylePresetEditorModel 支持按光标位置精准加减权重且不拆断含空格数字词条")
    func cursorScopedWeightAdjustmentInGenerateAndRecipeModels() throws {
        let model = TestModelFactory.makeGenerateModel()
        model.activePromptSegment = .positive
        model.positivePrompt = "1girl, A 3, silver hair"

        // 光标停在第二段 "A 3" 中间，连续两次增强都只改 "A 3"
        let firstSelection = try #require(model.adjustActivePromptWeight(strengthen: true, selection: 8..<8))
        #expect(model.positivePrompt == "1girl, 1.1::A 3::, silver hair")

        let secondSelection = try #require(model.adjustActivePromptWeight(strengthen: true, selection: firstSelection))
        #expect(model.positivePrompt == "1girl, 1.2::A 3::, silver hair")

        _ = model.adjustActivePromptWeight(strengthen: false, selection: secondSelection)
        #expect(model.positivePrompt == "1girl, 1.1::A 3::, silver hair")

        // 配方编辑器同样支持正负向光标定点调权
        var draft = StylePresetDraft.newBlank()
        draft.name = "测试"
        draft.positivePrompt = "artist:foo 3, painterly, soft light"
        draft.negativePrompt = "lowres, bad hands, blurry"
        let recipeModel = StylePresetEditorModel(
            draft: draft,
            tagCatalog: InMemoryTagCatalogRepository(),
            isMagicPromptConfigured: false
        )
        let posSel = try #require(recipeModel.adjustWeight(for: .positive, strengthen: true, selection: 3..<3))
        #expect(recipeModel.draft.positivePrompt == "1.1::artist:foo 3::, painterly, soft light")
        _ = recipeModel.adjustWeight(for: .positive, strengthen: true, selection: posSel)
        #expect(recipeModel.draft.positivePrompt == "1.2::artist:foo 3::, painterly, soft light")

        _ = recipeModel.adjustWeight(for: .negative, strengthen: false, selection: 10..<10)
        #expect(recipeModel.draft.negativePrompt == "lowres, 0.9::bad hands::, blurry")
    }

    @Test("PromptTagHelper 整理提示词时保持含空格数字的数值权重块完整不被拆段")
    func formatPromptPreservesSpaceNumberWeightBlocks() {
        let formatted = PromptTagHelper.formatPrompt("1.2::year 2024::, 1girl, 1.5::A 3::, ::")
        #expect(formatted.contains("1.2::year 2024::"))
        #expect(formatted.contains("1.5::A 3::"))
        let parsed = PromptTagParser.parse(formatted)
        #expect(parsed.contains { $0.text == "A 3" && $0.emphasis == .numeric(Decimal(string: "1.5") ?? 0) })
        #expect(parsed.contains { $0.text == "year 2024" && $0.emphasis == .numeric(Decimal(string: "1.2") ?? 0) })
        #expect(!parsed.contains { $0.text == "A" })
    }

    @Test("PromptTagHelper 光标位于句中、句首与句尾时的词节提取、共现上下文提取与原地替换落点")
    func cursorAwareFragmentContextAndInPlaceReplacement() {
        // 1. 句中词尾：1girl, blu|, solo
        let midPrompt = "1girl, blu, solo"
        let midCursor = 10
        #expect(PromptTagHelper.activeFragment(in: midPrompt, cursorOffset: midCursor) == "blu")
        #expect(PromptTagHelper.completedContextTokens(in: midPrompt, cursorOffset: midCursor) == ["1girl", "solo"])

        let midReplaced = PromptTagHelper.applySuggestion("blue eyes", to: midPrompt, cursorOffset: midCursor)
        #expect(midReplaced.text == "1girl, blue eyes, solo")
        #expect(midReplaced.cursorOffset == "1girl, blue eyes, ".count)

        // 2. 在刚替换后的落点 `1girl, blue eyes, |solo` 继续插入共现词条，无损保留后续词条
        #expect(PromptTagHelper.activeFragment(in: midReplaced.text, cursorOffset: midReplaced.cursorOffset) == "")
        #expect(
            PromptTagHelper.completedContextTokens(in: midReplaced.text, cursorOffset: midReplaced.cursorOffset) == [
                "1girl", "blue eyes", "solo",
            ])
        let chained = PromptTagHelper.applySuggestion(
            "long hair",
            to: midReplaced.text,
            cursorOffset: midReplaced.cursorOffset
        )
        #expect(chained.text == "1girl, blue eyes, long hair, solo")
        #expect(chained.cursorOffset == "1girl, blue eyes, long hair, ".count)

        // 3. 句中空词节 `1girl, |, solo`：触发前后文共现预测且替换后无双逗号
        let emptyClausePrompt = "1girl, , solo"
        let emptyClauseCursor = 7
        #expect(PromptTagHelper.activeFragment(in: emptyClausePrompt, cursorOffset: emptyClauseCursor) == "")
        #expect(
            PromptTagHelper.completedContextTokens(in: emptyClausePrompt, cursorOffset: emptyClauseCursor) == [
                "1girl", "solo",
            ])
        let filledEmpty = PromptTagHelper.applySuggestion(
            "blue eyes",
            to: emptyClausePrompt,
            cursorOffset: emptyClauseCursor
        )
        #expect(filledEmpty.text == "1girl, blue eyes, solo")
        #expect(filledEmpty.cursorOffset == "1girl, blue eyes, ".count)

        // 4. 词中替换 `1girl, silv|er, solo`：仅以词节起点到光标做检索，替换整节不残留 `er`
        let insideWordPrompt = "1girl, silver, solo"
        let insideWordCursor = 11
        #expect(PromptTagHelper.activeFragment(in: insideWordPrompt, cursorOffset: insideWordCursor) == "silv")
        let insideReplaced = PromptTagHelper.applySuggestion(
            "silver hair",
            to: insideWordPrompt,
            cursorOffset: insideWordCursor
        )
        #expect(insideReplaced.text == "1girl, silver hair, solo")
        #expect(insideReplaced.cursorOffset == "1girl, silver hair, ".count)

        // 5. 句首改写 `blu|, 1girl` 与句首纯插入 `|1girl, solo`
        let leadingEdit = "blu, 1girl"
        #expect(PromptTagHelper.activeFragment(in: leadingEdit, cursorOffset: 3) == "blu")
        #expect(PromptTagHelper.completedContextTokens(in: leadingEdit, cursorOffset: 3) == ["1girl"])
        let leadingReplaced = PromptTagHelper.applySuggestion("blue eyes", to: leadingEdit, cursorOffset: 3)
        #expect(leadingReplaced.text == "blue eyes, 1girl")
        #expect(leadingReplaced.cursorOffset == "blue eyes, ".count)

        let headInsertPrompt = "1girl, solo"
        #expect(PromptTagHelper.activeFragment(in: headInsertPrompt, cursorOffset: 0) == "")
        #expect(PromptTagHelper.completedContextTokens(in: headInsertPrompt, cursorOffset: 0) == ["1girl", "solo"])
        let headInserted = PromptTagHelper.applySuggestion("masterpiece", to: headInsertPrompt, cursorOffset: 0)
        #expect(headInserted.text == "masterpiece, 1girl, solo")
        #expect(headInserted.cursorOffset == "masterpiece, ".count)

        // 6. 句尾退化行为与禁用词条跳过
        let tailPrompt = "1girl, /*hat*/, silver ha"
        #expect(PromptTagHelper.activeFragment(in: tailPrompt, cursorOffset: nil) == "silver ha")
        #expect(PromptTagHelper.completedContextTokens(in: tailPrompt, cursorOffset: nil) == ["1girl"])
        let tailReplaced = PromptTagHelper.applySuggestion("silver hair", to: tailPrompt, cursorOffset: nil)
        #expect(tailReplaced.text == "1girl, /*hat*/, silver hair, ")
        #expect(tailReplaced.cursorOffset == tailReplaced.text.count)

        // 7. GenerateModel.applyTagSuggestion 同步写回文本、SelectionTracker 与 pendingPromptSelection
        let model = TestModelFactory.makeGenerateModel()
        model.promptEditorMode = .text
        model.positivePrompt = "1girl, blu, solo"
        model.promptSelectionTracker.setCharacterOffsets(10..<10, in: model.positivePrompt)
        model.applyTagSuggestion(TagSuggestion(tag: "blue eyes", count: 500_000))
        #expect(model.positivePrompt == "1girl, blue eyes, solo")
        let expectedOffset = "1girl, blue eyes, ".count
        #expect(model.pendingPromptSelection == expectedOffset..<expectedOffset)
        #expect(model.promptSelectionTracker.cursorOffset(in: model.positivePrompt) == expectedOffset)
    }
}
