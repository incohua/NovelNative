import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct PromptAssistantModelTests {
    @Test("标签补全防抖调度可命中本地词库并在清空时取消重置")
    func schedulesLocalTagSuggestionsAndClears() async throws {
        let settings = TestModelFactory.makeSettingsModel()
        let catalog = InMemoryTagCatalogRepository.previewSample()
        let cooccurrence = InMemoryCooccurrenceDataPackManager(initiallyInstalled: false)
        let orchestrator = TagCompletionOrchestrator(
            tagCatalog: catalog,
            cooccurrencePack: cooccurrence,
            danbooruOnline: nil
        )
        let translationCoordinator = PromptTranslationCoordinator(
            settingsStore: InMemoryTranslationSettingsStore(),
            engines: []
        )
        let assistant = PromptAssistantModel(
            settings: settings,
            completionOrchestrator: orchestrator,
            translationCoordinator: translationCoordinator
        )

        assistant.scheduleTagSuggestions(
            for: "1girl, sil",
            segment: .positive,
            model: .v45Full,
            debounceMilliseconds: 0
        )
        try await Task.sleep(for: .milliseconds(40))
        #expect(!assistant.tagSuggestions.isEmpty)

        assistant.clearSuggestions()
        #expect(assistant.tagSuggestions.isEmpty)
    }

    @Test("未配置 AI 模型时弹出配置引导，外部变更可复用单步撤销状态机")
    func unconfiguredAlertAndExternalUndoStateMachine() {
        let settings = TestModelFactory.makeSettingsModel()
        let orchestrator = TagCompletionOrchestrator(
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            cooccurrencePack: InMemoryCooccurrenceDataPackManager(initiallyInstalled: false),
            danbooruOnline: nil
        )
        let translationCoordinator = PromptTranslationCoordinator(
            settingsStore: InMemoryTranslationSettingsStore(),
            engines: []
        )
        let assistant = PromptAssistantModel(
            settings: settings,
            completionOrchestrator: orchestrator,
            translationCoordinator: translationCoordinator
        )

        var errorMessages: [String] = []
        assistant.runMagicPrompt(
            .builtIn(.refine),
            segment: .positive,
            originalText: "1girl",
            onApplyResult: { _, _ in },
            onError: { errorMessages.append($0) }
        )
        #expect(assistant.isMagicPromptUnconfiguredAlertPresented)
        #expect(errorMessages.isEmpty)

        assistant.recordExternalUndoableChange(segment: .positive, previousText: "old prompt")
        #expect(assistant.canUndoMagicPrompt(for: .positive))
        #expect(!assistant.canUndoMagicPrompt(for: .negative))
        #expect(assistant.magicPromptSuccessCount == 1)

        var restored: (String, PromptSegment)?
        assistant.undoMagicPrompt { text, segment in
            restored = (text, segment)
        }
        #expect(restored?.0 == "old prompt")
        #expect(restored?.1 == .positive)
        #expect(assistant.magicPromptState == .idle)
    }
}
