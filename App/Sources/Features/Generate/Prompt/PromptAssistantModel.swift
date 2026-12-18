import Foundation
import NovelCore
import Observation

/// 提示词智能助手子域 Model：
/// 独立承载标签联想防抖调度（本地 FTS5 / 共现预测 / 多引擎翻译兜底 / Danbooru / 官方接口）
/// 与 AI 魔法提示词润色状态机，隔离异步 `Task` 与撤销快照生命周期，避免与生图/画布状态互踩。
@MainActor
@Observable
final class PromptAssistantModel {
    private struct SuggestionScheduleKey: Equatable {
        let source: String
        let segment: PromptSegment
        let cursorOffset: Int?
    }

    private(set) var tagSuggestions: [TagSuggestion] = []
    private(set) var isEligibleForCooccurrencePrediction = false
    private(set) var magicPromptState: MagicPromptState = .idle
    private(set) var magicPromptSuccessCount = 0
    private(set) var magicPromptErrorCount = 0
    var isMagicPromptUnconfiguredAlertPresented = false

    private let settings: SettingsModel
    private let completionOrchestrator: TagCompletionOrchestrator
    private let translationCoordinator: PromptTranslationCoordinator

    @ObservationIgnored private var tagSuggestionTask: Task<Void, Never>?
    @ObservationIgnored private var lastScheduledSuggestionKey: SuggestionScheduleKey?
    @ObservationIgnored private var lastScheduledSuggestionWasImmediate = false
    @ObservationIgnored private var magicPromptTask: Task<Void, Never>?
    @ObservationIgnored private var magicPromptRunToken: UUID?

    init(
        settings: SettingsModel,
        completionOrchestrator: TagCompletionOrchestrator,
        translationCoordinator: PromptTranslationCoordinator
    ) {
        self.settings = settings
        self.completionOrchestrator = completionOrchestrator
        self.translationCoordinator = translationCoordinator
    }

    var isRunningMagicPrompt: Bool {
        magicPromptState.isRunning
    }

    func isRunningMagicPrompt(for segment: PromptSegment) -> Bool {
        magicPromptState.isRunning(for: segment)
    }

    func canUndoMagicPrompt(for segment: PromptSegment) -> Bool {
        magicPromptState.canUndo(for: segment)
    }

    func handleCooccurrenceOfferTap() {
        if settings.catalogPacks.cooccurrencePackStatus.isBusy {
            settings.catalogPacks.cancelCooccurrencePackDownload()
        } else {
            settings.catalogPacks.downloadCooccurrencePack()
        }
    }

    func scheduleTagSuggestions(
        for fullPrompt: String,
        segment: PromptSegment,
        model selectedModel: NovelImageModel,
        cursorOffset: Int? = nil,
        debounceMilliseconds: Int = 60
    ) {
        let scheduleKey = SuggestionScheduleKey(
            source: fullPrompt,
            segment: segment,
            cursorOffset: cursorOffset
        )
        if debounceMilliseconds > 0, lastScheduledSuggestionWasImmediate, lastScheduledSuggestionKey == scheduleKey {
            lastScheduledSuggestionWasImmediate = false
            return
        }
        lastScheduledSuggestionKey = scheduleKey
        lastScheduledSuggestionWasImmediate = debounceMilliseconds == 0
        tagSuggestionTask?.cancel()

        // 防抖前仅做极轻量 O(N) 空态快筛（不调用 PromptTagParser / completedContextTokens）
        let fragment = PromptTagHelper.activeFragment(in: fullPrompt, cursorOffset: cursorOffset)
        let allowPrediction = segment == .positive
        let shouldSearchLocal = PromptTagHelper.shouldQueryFragment(fragment)
        let mightPredictNext =
            fragment.isEmpty
            && allowPrediction
            && PromptTagHelper.hasContextOutsideActiveClause(in: fullPrompt, cursorOffset: cursorOffset)

        guard shouldSearchLocal || mightPredictNext else {
            if !tagSuggestions.isEmpty {
                tagSuggestions = []
            }
            if isEligibleForCooccurrencePrediction {
                isEligibleForCooccurrencePrediction = false
            }
            return
        }

        let language = PromptTagHelper.detectLanguage(for: fragment)
        let orchestrator = completionOrchestrator
        let isDanbooruEnabled = settings.catalogPacks.danbooruAutocompleteEnabled

        tagSuggestionTask = Task { [weak self] in
            guard let self else { return }
            if debounceMilliseconds > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(debounceMilliseconds))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }

            // 重度的全量词法切分后置到防抖结束后执行，避免每次敲键都跑 PromptTagParser
            let existingTokens = PromptTagHelper.completedContextTokens(
                in: fullPrompt,
                cursorOffset: cursorOffset
            )
            let shouldPredictNext = fragment.isEmpty && allowPrediction && !existingTokens.isEmpty
            if self.isEligibleForCooccurrencePrediction != shouldPredictNext {
                self.isEligibleForCooccurrencePrediction = shouldPredictNext
            }
            guard shouldSearchLocal || shouldPredictNext else {
                if !self.tagSuggestions.isEmpty {
                    self.tagSuggestions = []
                }
                return
            }

            let localItems = await orchestrator.localSuggestions(
                fragment: fragment,
                existingTags: existingTokens,
                allowCooccurrencePrediction: allowPrediction,
                limit: 30
            )
            guard !Task.isCancelled else { return }
            self.tagSuggestions = localItems

            var mergedItems = localItems
            let canFallbackTranslate =
                localItems.isEmpty
                && shouldSearchLocal
                && PromptTranslationCoordinator.containsHanCharacters(fragment)
            let canQueryDanbooru = isDanbooruEnabled && orchestrator.danbooruOnline != nil
            let canQueryOfficial =
                shouldSearchLocal
                && self.settings.isOfficialSelected
                && self.settings.hasConfiguredActiveToken

            guard canFallbackTranslate || canQueryDanbooru || canQueryOfficial else {
                return
            }

            // 本地结果毫秒级先出；中文未命中词库时防抖 ~350ms 触发多引擎快速翻译兜底，在线词库延迟 200ms
            if debounceMilliseconds > 0 {
                let extraDelay = canFallbackTranslate ? 290 : 200
                do {
                    try await Task.sleep(for: .milliseconds(extraDelay))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }

            if canFallbackTranslate {
                if let translated = await self.translationCoordinator.translateChineseToEnglish(fragment) {
                    guard !Task.isCancelled else { return }
                    let suggestion = TagSuggestion(
                        tag: translated.englishText,
                        englishTag: translated.englishText,
                        count: 0,
                        localizedTranslation: fragment,
                        source: .machineTranslation,
                        translationEngine: translated.engine
                    )
                    mergedItems = [suggestion]
                    self.tagSuggestions = mergedItems
                }
            }

            if canQueryDanbooru {
                let danbooruItems = await orchestrator.danbooruRemoteSuggestions(
                    fragment: fragment,
                    existingTags: existingTokens,
                    allowCooccurrencePrediction: allowPrediction,
                    limit: 30
                )
                guard !Task.isCancelled else { return }
                if !danbooruItems.isEmpty {
                    mergedItems = await orchestrator.mergeLocal(
                        mergedItems,
                        withRemote: danbooruItems,
                        limit: 30
                    )
                    guard !Task.isCancelled else { return }
                    self.tagSuggestions = mergedItems
                }
            }

            if canQueryOfficial, let service = try? self.settings.makeActiveImageService() {
                do {
                    let remoteItems = try await service.suggestTags(
                        prompt: fragment,
                        model: selectedModel,
                        language: language
                    )
                    guard !Task.isCancelled else { return }
                    mergedItems = await orchestrator.mergeLocal(
                        mergedItems,
                        withRemote: remoteItems,
                        limit: 30
                    )
                    guard !Task.isCancelled else { return }
                    self.tagSuggestions = mergedItems
                } catch {
                    // 本地与 Danbooru 结果已展示，官方接口失败静默保持当前列表
                }
            }
        }
    }

    /// 供多角色面板与配方编辑页复用的本地词库联想与共现预测查询。
    func suggestAuxiliaryTags(for fullPrompt: String, allowPrediction: Bool) async -> [TagSuggestion] {
        let fragment = PromptTagHelper.currentTrailingFragment(in: fullPrompt)
        let existing = PromptTagHelper.completedLeadingTokens(in: fullPrompt)
        return await completionOrchestrator.localSuggestions(
            fragment: fragment,
            existingTags: existing,
            allowCooccurrencePrediction: allowPrediction,
            limit: 20
        )
    }

    func clearSuggestions() {
        tagSuggestionTask?.cancel()
        tagSuggestionTask = nil
        lastScheduledSuggestionKey = nil
        lastScheduledSuggestionWasImmediate = false
        tagSuggestions = []
        if isEligibleForCooccurrencePrediction {
            isEligibleForCooccurrencePrediction = false
        }
    }

    func runMagicPrompt(
        _ request: AIPromptExecutionRequest,
        segment targetSegment: PromptSegment,
        originalText: String,
        onApplyResult: @escaping (String, PromptSegment) -> Void,
        onError: @escaping (String) -> Void
    ) {
        guard settings.llm.hasConfiguredActiveLLM else {
            isMagicPromptUnconfiguredAlertPresented = true
            return
        }

        if request.requiresNonEmptyPrompt,
            originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            onError(APIErrorMessage.message(forLLMError: .emptyPrompt))
            magicPromptErrorCount += 1
            return
        }

        var effectiveRequest = request
        if case .customInstruction(let rawInstruction) = request {
            let trimmedInstruction = rawInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedInstruction.isEmpty else {
                onError(APIErrorMessage.message(forLLMError: .emptyInstruction))
                magicPromptErrorCount += 1
                return
            }
            settings.llm.recordRecentCustomInstruction(trimmedInstruction)
            effectiveRequest = .customInstruction(trimmedInstruction)
        }

        magicPromptTask?.cancel()
        let runToken = UUID()
        magicPromptRunToken = runToken
        magicPromptState = .running(targetSegment)
        let isNegative = targetSegment == .negative

        magicPromptTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.magicPromptRunToken == runToken {
                    if self.magicPromptState == .running(targetSegment) {
                        self.magicPromptState = .idle
                    }
                    self.magicPromptTask = nil
                    self.magicPromptRunToken = nil
                }
            }
            do {
                let transformed = try await self.settings.llm.transformPrompt(
                    originalText,
                    request: effectiveRequest,
                    isNegative: isNegative
                )
                guard !Task.isCancelled, self.magicPromptRunToken == runToken else { return }
                self.magicPromptState = .canUndo(targetSegment, previousText: originalText)
                onApplyResult(transformed, targetSegment)
                self.resetSuggestionTrackingAndClear()
                self.magicPromptSuccessCount += 1
            } catch LLMError.cancelled {
                // 用户主动取消，不弹报错
            } catch let error as LLMError {
                guard !Task.isCancelled, self.magicPromptRunToken == runToken else { return }
                onError(APIErrorMessage.message(forLLMError: error))
                self.magicPromptErrorCount += 1
            } catch {
                guard !Task.isCancelled, self.magicPromptRunToken == runToken else { return }
                onError(APIErrorMessage.message(forLLMError: .requestFailed(statusCode: nil)))
                self.magicPromptErrorCount += 1
            }
        }
    }

    func cancelMagicPrompt() {
        magicPromptRunToken = nil
        magicPromptTask?.cancel()
        magicPromptTask = nil
        if magicPromptState.isRunning {
            magicPromptState = .idle
        }
    }

    func undoMagicPrompt(onApplyBackup: (String, PromptSegment) -> Void) {
        guard let (segment, backup) = magicPromptState.undoPayload else { return }
        onApplyBackup(backup, segment)
        magicPromptState = .idle
        resetSuggestionTrackingAndClear()
    }

    func clearMagicPromptUndo() {
        if case .canUndo = magicPromptState {
            magicPromptState = .idle
        }
    }

    /// 供外部一次性写回（例如 AI 看图反推结果应用）复用同一套单步撤销状态机。
    func recordExternalUndoableChange(segment: PromptSegment, previousText: String) {
        cancelMagicPrompt()
        magicPromptState = .canUndo(segment, previousText: previousText)
        resetSuggestionTrackingAndClear()
        magicPromptSuccessCount += 1
    }

    private func resetSuggestionTrackingAndClear() {
        lastScheduledSuggestionKey = nil
        lastScheduledSuggestionWasImmediate = false
        tagSuggestions = []
        if isEligibleForCooccurrencePrediction {
            isEligibleForCooccurrencePrediction = false
        }
    }
}
