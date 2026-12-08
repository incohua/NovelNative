import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct StylePresetEditorModelTests {
    private func makeDraft(
        name: String,
        positivePrompt: String = "",
        negativePrompt: String = ""
    ) -> StylePresetDraft {
        var draft = StylePresetDraft.newBlank()
        draft.name = name
        draft.positivePrompt = positivePrompt
        draft.negativePrompt = negativePrompt
        return draft
    }

    @Test("标签草稿提交、整理与保存前自动合并正负向草稿")
    func commitsTagDraftsAndPreparesSave() {
        let model = StylePresetEditorModel(
            draft: makeDraft(name: "赛博厚涂", positivePrompt: "painterly", negativePrompt: "blurry"),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            isMagicPromptConfigured: false
        )

        model.positiveTagDraft = "neon glow"
        model.negativeTagDraft = "lowres"
        let finalized = model.prepareDraftForSave()

        #expect(finalized.positivePrompt == "painterly, neon glow, ")
        #expect(finalized.negativePrompt == "blurry, lowres, ")
        #expect(model.positiveTagDraft.isEmpty)
        #expect(model.negativeTagDraft.isEmpty)

        #expect(model.formatPrompt(for: .positive))
        #expect(model.draft.positivePrompt == "neon glow, painterly")
    }

    @Test("标签联想防抖命中本地词库并在应用联想词后写回对应提示词")
    func schedulesAndAppliesTagSuggestions() async throws {
        let model = StylePresetEditorModel(
            draft: makeDraft(name: "测试配方", positivePrompt: "1girl, sil"),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            isMagicPromptConfigured: false,
            suggestionDebounce: .zero
        )

        model.scheduleSuggestions(positiveFocus: .text, negativeFocus: nil)
        try await Task.sleep(for: .milliseconds(30))

        let first = try #require(model.displayedSuggestions.first)
        #expect(model.isSuggestionStripVisible)

        model.applySuggestion(first, positiveFocus: .text, negativeFocus: nil)
        #expect(!model.isSuggestionStripVisible)
        #expect(model.draft.positivePrompt.contains(first.insertionTag))
    }

    @Test("AI 魔法指令执行成功后支持单步撤销，且用户手动编辑自动清除撤销快照")
    func magicPromptRunUndoAndInvalidateOnEdit() async throws {
        var recordedInstructions: [String] = []
        let model = StylePresetEditorModel(
            draft: makeDraft(name: "魔法测试", positivePrompt: "1girl, rain"),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            isMagicPromptConfigured: true,
            onRunMagicPrompt: { _, _ in
                "1girl, rain, cinematic neon lighting"
            },
            onRecordCustomInstruction: { instruction in
                recordedInstructions.append(instruction)
            }
        )

        model.runMagicPrompt(.customInstruction("  加上霓虹光影  "), for: .positive)
        try await Task.sleep(for: .milliseconds(40))

        #expect(recordedInstructions == ["加上霓虹光影"])
        #expect(model.draft.positivePrompt == "1girl, rain, cinematic neon lighting")
        #expect(model.magicState == .canUndo(.positive, previousText: "1girl, rain"))
        #expect(model.positiveMagicSuccessCount == 1)

        model.undoMagicPrompt()
        #expect(model.draft.positivePrompt == "1girl, rain")
        #expect(model.magicState == .idle)

        model.runMagicPrompt(.builtIn(.refine), for: .positive)
        try await Task.sleep(for: .milliseconds(40))
        #expect(model.magicState.canUndo(for: .positive))

        model.handlePromptChanged(
            segment: .positive,
            oldValue: model.draft.positivePrompt,
            newValue: "1girl, manual edit"
        )
        #expect(model.magicState == .idle)
    }

    @Test("Img2Prompt 子面板回传结果合并正向提示词并支持单步撤销")
    func appliesImg2PromptOutcomeWithUndo() {
        let model = StylePresetEditorModel(
            draft: makeDraft(name: "反推测试", positivePrompt: "1girl"),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            isMagicPromptConfigured: true
        )

        model.pendingImg2PromptOutcome = .applyPrompt("silver hair, serafuku", replace: false)
        model.handlePostChildSheetDismiss()

        #expect(model.draft.positivePrompt == "1girl, silver hair, serafuku")
        #expect(model.magicState == .canUndo(.positive, previousText: "1girl"))
        #expect(model.positiveMagicSuccessCount == 1)

        model.undoMagicPrompt()
        #expect(model.draft.positivePrompt == "1girl")
    }

    @Test("导入 Vibe 文件遵循最大 16 张上限并可移除单条")
    func importsVibeFilesRespectingMaximumLimit() {
        let model = StylePresetEditorModel(
            draft: makeDraft(name: "Vibe 配方"),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            isMagicPromptConfigured: false
        )

        let files = (0..<20).compactMap { index in
            VibeTransferFile.makePreencoded(
                encodedData: Data([UInt8(index)]),
                model: .v45Full,
                informationExtracted: 1.0,
                strength: 0.6,
                sourceImageData: Data([0x01, UInt8(index)]),
                thumbnailData: nil,
                name: "vibe-\(index)"
            )
        }
        model.appendImportedVibeFiles(files)
        #expect(model.draft.vibeItems.count == StylePresetDraft.maxVibeAttachmentCount)

        if let firstID = model.draft.vibeItems.first?.id {
            model.removeVibeItem(id: firstID)
            #expect(model.draft.vibeItems.count == StylePresetDraft.maxVibeAttachmentCount - 1)
        }
    }
}
