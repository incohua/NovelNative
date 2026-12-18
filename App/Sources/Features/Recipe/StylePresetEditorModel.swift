import Foundation
import NovelCore
import Observation
import PhotosUI
import SwiftUI

/// 配方编辑页独立状态与异步编排 Model：
/// 接管标签补全防抖调度、封面/Vibe 选图与文件导入、AI 魔法指令状态机与 Img2Prompt 编排，
/// 让 `StylePresetEditorSheet` 回归纯声明式表单，并完整支持无 UIKit 弹窗依赖的单元测试。
@MainActor
@Observable
final class StylePresetEditorModel {
    enum ActiveEditorSheet: Identifiable {
        case customInstruction(PromptSegment)
        case img2Prompt(Img2PromptRequestContext)

        var id: String {
            switch self {
            case .customInstruction(let segment):
                return "custom-instruction-\(segment == .positive ? "positive" : "negative")"
            case .img2Prompt(let context):
                return "img2prompt-\(context.id.uuidString)"
            }
        }
    }

    var draft: StylePresetDraft
    var positiveEditorMode: PromptEditorMode = .text
    var positiveTagDraft = ""
    var negativeEditorMode: PromptEditorMode = .text
    var negativeTagDraft = ""
    private(set) var sourceTagTranslations: [String: String] = [:]
    private(set) var displayedSuggestions: [TagSuggestion] = []
    var isSuggestionStripVisible = false
    var isSuggestionStripExpanded = false
    var isVibeFileImporterPresented = false
    private(set) var magicState: MagicPromptState = .idle
    private(set) var positiveMagicSuccessCount = 0
    private(set) var positiveMagicErrorCount = 0
    private(set) var negativeMagicSuccessCount = 0
    private(set) var negativeMagicErrorCount = 0
    var isMagicUnconfiguredAlertPresented = false
    var activeEditorSheet: ActiveEditorSheet?
    var isImg2PromptPhotoPickerPresented = false
    var pendingImg2PromptOutcome: Img2PromptSheetOutcome?
    private(set) var alertTitle = String(localized: "读取图片失败")
    var alertMessage: String?

    private let tagCatalog: any TagCatalogQuerying
    private let isMagicPromptConfigured: Bool
    private let onRunMagicPrompt: ((String, AIPromptExecutionRequest) async throws -> String)?
    private let onRunNegativeMagicPrompt: ((String, AIPromptExecutionRequest) async throws -> String)?
    private let onRecordCustomInstruction: ((String) -> Void)?
    @ObservationIgnored private let suggestionDebounce: Duration
    @ObservationIgnored private let pickerSettleDuration: Duration
    @ObservationIgnored private var isApplyingMagicUpdate = false
    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    @ObservationIgnored private var coverLoadTask: Task<Void, Never>?
    @ObservationIgnored private var vibeLoadTask: Task<Void, Never>?
    @ObservationIgnored private var magicTask: Task<Void, Never>?
    @ObservationIgnored private var magicRunToken: UUID?
    @ObservationIgnored private var img2PromptLoadTask: Task<Void, Never>?

    init(
        draft: StylePresetDraft,
        tagCatalog: any TagCatalogQuerying,
        isMagicPromptConfigured: Bool,
        onRunMagicPrompt: ((String, AIPromptExecutionRequest) async throws -> String)? = nil,
        onRunNegativeMagicPrompt: ((String, AIPromptExecutionRequest) async throws -> String)? = nil,
        onRecordCustomInstruction: ((String) -> Void)? = nil,
        suggestionDebounce: Duration = .milliseconds(50),
        pickerSettleDuration: Duration = .milliseconds(320)
    ) {
        self.draft = draft
        self.tagCatalog = tagCatalog
        self.isMagicPromptConfigured = isMagicPromptConfigured
        self.onRunMagicPrompt = onRunMagicPrompt
        self.onRunNegativeMagicPrompt = onRunNegativeMagicPrompt
        self.onRecordCustomInstruction = onRecordCustomInstruction
        self.suggestionDebounce = suggestionDebounce
        self.pickerSettleDuration = pickerSettleDuration
    }

    var isRunningMagicPrompt: Bool {
        magicState.isRunning
    }

    var canRunPositiveMagic: Bool {
        onRunMagicPrompt != nil
    }

    var canRunNegativeMagic: Bool {
        onRunNegativeMagicPrompt != nil
    }

    func loadSourceTagTranslations() async {
        guard !draft.sourceTags.isEmpty else { return }
        sourceTagTranslations = await tagCatalog.lookupTranslations(for: draft.sourceTags)
    }

    func cancelAllTasks() {
        suggestionTask?.cancel()
        suggestionTask = nil
        coverLoadTask?.cancel()
        coverLoadTask = nil
        vibeLoadTask?.cancel()
        vibeLoadTask = nil
        img2PromptLoadTask?.cancel()
        img2PromptLoadTask = nil
        cancelMagicPrompt()
        isSuggestionStripVisible = false
        isSuggestionStripExpanded = false
    }

    // MARK: - Prompt & Tag Editing

    func tagDraftContext(base prompt: String, draft tagDraft: String) -> String {
        var base = prompt
        while let last = base.last, last == "," || last == "，" || last.isWhitespace {
            base.removeLast()
        }
        return base.isEmpty ? tagDraft : "\(base), \(tagDraft)"
    }

    func activeSuggestionSource(
        positiveFocus: PromptEditorField?,
        negativeFocus: PromptEditorField?
    ) -> String {
        if negativeFocus == .draft {
            return tagDraftContext(base: draft.negativePrompt, draft: negativeTagDraft)
        }
        if negativeFocus == .text {
            return draft.negativePrompt
        }
        if positiveFocus == .draft {
            return tagDraftContext(base: draft.positivePrompt, draft: positiveTagDraft)
        }
        if positiveFocus == .text {
            return draft.positivePrompt
        }
        return ""
    }

    func handleFocusOrTextChange(
        positiveFocus: PromptEditorField?,
        negativeFocus: PromptEditorField?,
        animation: Animation? = nil
    ) {
        let isFocused = positiveFocus != nil || negativeFocus != nil
        if !isFocused {
            suggestionTask?.cancel()
            updateSuggestions([], isAnyPromptFieldFocused: false, animation: animation)
        } else {
            scheduleSuggestions(
                positiveFocus: positiveFocus,
                negativeFocus: negativeFocus,
                animation: animation
            )
        }
    }

    func scheduleSuggestions(
        positiveFocus: PromptEditorField?,
        negativeFocus: PromptEditorField?,
        animation: Animation? = nil
    ) {
        suggestionTask?.cancel()
        let isFocused = positiveFocus != nil || negativeFocus != nil
        guard isFocused else {
            updateSuggestions([], isAnyPromptFieldFocused: false, animation: animation)
            return
        }
        let source = activeSuggestionSource(positiveFocus: positiveFocus, negativeFocus: negativeFocus)
        let fragment = PromptTagHelper.currentTrailingFragment(in: source)
        guard PromptTagHelper.shouldQueryFragment(fragment) else {
            updateSuggestions([], isAnyPromptFieldFocused: true, animation: animation)
            return
        }
        let catalog = tagCatalog
        let debounce = suggestionDebounce
        suggestionTask = Task { [weak self] in
            if debounce > .zero {
                do {
                    try await Task.sleep(for: debounce)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled else { return }
            let items = (try? await catalog.searchTags(prefix: fragment, limit: 20)) ?? []
            guard !Task.isCancelled else { return }
            self?.updateSuggestions(items, isAnyPromptFieldFocused: true, animation: animation)
        }
    }

    func updateSuggestions(
        _ items: [TagSuggestion],
        isAnyPromptFieldFocused: Bool,
        animation: Animation? = nil
    ) {
        let shouldShow = isAnyPromptFieldFocused && !items.isEmpty
        if shouldShow {
            guard !isSuggestionStripVisible || displayedSuggestions != items else {
                return
            }
            applyOptionalAnimation(animation) {
                displayedSuggestions = items
                isSuggestionStripVisible = true
            }
        } else {
            guard isSuggestionStripVisible || isSuggestionStripExpanded else {
                return
            }
            applyOptionalAnimation(animation) {
                isSuggestionStripVisible = false
                isSuggestionStripExpanded = false
            }
        }
    }

    func applySuggestion(
        _ item: TagSuggestion,
        positiveFocus: PromptEditorField?,
        negativeFocus: PromptEditorField?,
        animation: Animation? = nil
    ) {
        if negativeFocus == .draft {
            commitNegativeTagDraft(item.insertionTag)
        } else if negativeFocus == .text {
            draft.negativePrompt = PromptTagHelper.replacingTrailingFragment(
                in: draft.negativePrompt,
                with: item.insertionTag
            )
        } else if positiveFocus == .draft {
            commitPositiveTagDraft(item.insertionTag)
        } else if positiveFocus == .text {
            draft.positivePrompt = PromptTagHelper.replacingTrailingFragment(
                in: draft.positivePrompt,
                with: item.insertionTag
            )
        }
        updateSuggestions(
            [], isAnyPromptFieldFocused: positiveFocus != nil || negativeFocus != nil, animation: animation)
    }

    func commitPositiveTagDraft(_ insertion: String? = nil) {
        let tag = (insertion ?? positiveTagDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return }
        var base = draft.positivePrompt
        while let last = base.last, last == "," || last == "，" || last.isWhitespace {
            base.removeLast()
        }
        draft.positivePrompt = (base.isEmpty ? "" : "\(base), ") + tag + ", "
        positiveTagDraft = ""
    }

    func commitNegativeTagDraft(_ insertion: String? = nil) {
        let tag = (insertion ?? negativeTagDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty else { return }
        var base = draft.negativePrompt
        while let last = base.last, last == "," || last == "，" || last.isWhitespace {
            base.removeLast()
        }
        draft.negativePrompt = (base.isEmpty ? "" : "\(base), ") + tag + ", "
        negativeTagDraft = ""
    }

    @discardableResult
    func formatPrompt(for segment: PromptSegment) -> Bool {
        let current = promptText(for: segment)
        let formatted = PromptTagHelper.formatPrompt(current)
        let changed = formatted != current
        if changed {
            setPromptText(formatted, for: segment)
        }
        return changed
    }

    @discardableResult
    func adjustWeight(
        for segment: PromptSegment,
        strengthen: Bool,
        selection: Range<Int>? = nil
    ) -> Range<Int>? {
        guard
            let result = PromptTagHelper.adjustingTokenWeight(
                in: promptText(for: segment),
                selection: selection,
                strengthen: strengthen,
                style: .numeric(allowsNegative: true)
            )
        else {
            return nil
        }
        setPromptText(result.text, for: segment)
        return result.selection
    }

    func adjustTrailingWeight(for segment: PromptSegment, strengthen: Bool) {
        adjustWeight(for: segment, strengthen: strengthen, selection: nil)
    }

    func updateTag(for segment: PromptSegment, at index: Int, newText: String) {
        if let updated = PromptTagEditor.replacingText(promptText(for: segment), tokenAt: index, with: newText) {
            setPromptText(updated, for: segment)
        }
    }

    func adjustTagWeight(for segment: PromptSegment, at index: Int, step: Int) {
        if let updated = PromptTagEditor.adjusting(
            promptText(for: segment),
            tokenAt: index,
            step: step,
            style: .numeric(allowsNegative: true)
        ) {
            setPromptText(updated, for: segment)
        }
    }

    func resetTagWeight(for segment: PromptSegment, at index: Int) {
        if let updated = PromptTagEditor.resettingWeight(promptText(for: segment), tokenAt: index) {
            setPromptText(updated, for: segment)
        }
    }

    func toggleTagDisabled(for segment: PromptSegment, at index: Int) {
        if let updated = PromptTagEditor.togglingDisabled(promptText(for: segment), tokenAt: index) {
            setPromptText(updated, for: segment)
        }
    }

    func removeTag(for segment: PromptSegment, at index: Int) {
        if let updated = PromptTagEditor.removing(promptText(for: segment), tokenAt: index) {
            setPromptText(updated, for: segment)
        }
    }

    func moveTag(for segment: PromptSegment, from fromIndex: Int, to toIndex: Int) {
        let current = promptText(for: segment)
        if let updated = PromptTagEditor.moving(current, tokenAt: fromIndex, to: toIndex),
            updated != current
        {
            setPromptText(updated, for: segment)
        }
    }

    func clearPrompt(for segment: PromptSegment, animation: Animation? = nil) {
        setPromptText("", for: segment)
        if magicState.canUndo(for: segment) {
            clearMagicUndo()
        }
        updateSuggestions([], isAnyPromptFieldFocused: false, animation: animation)
    }

    func handlePromptChanged(segment: PromptSegment, oldValue: String, newValue: String) {
        if !isApplyingMagicUpdate && magicState.canUndo(for: segment) && newValue != oldValue {
            clearMagicUndo()
        }
    }

    func prepareDraftForSave() -> StylePresetDraft {
        commitPositiveTagDraft()
        commitNegativeTagDraft()
        return draft
    }

    // MARK: - Cover & Vibe Import

    func removeVibeItem(id itemID: UUID, animation: Animation? = nil) {
        applyOptionalAnimation(animation) {
            draft.vibeItems.removeAll { $0.id == itemID }
        }
    }

    func appendImportedVibeFiles(_ files: [VibeTransferFile], animation: Animation? = nil) {
        let remaining = max(0, StylePresetDraft.maxVibeAttachmentCount - draft.vibeItems.count)
        guard remaining > 0 else { return }
        let newItems = files.prefix(remaining).map {
            RecipeVibeDraftItem.fromVibeTransferFile($0)
        }
        applyOptionalAnimation(animation) {
            draft.vibeItems.append(contentsOf: newItems)
        }
    }

    func handleVibeFileImportResult(_ result: Result<URL, any Error>, animation: Animation? = nil) {
        switch result {
        case .success(let url):
            vibeLoadTask?.cancel()
            vibeLoadTask = Task { [weak self] in
                do throws(RecipeAndVibeImportLoader.ImportError) {
                    let loaded = try await RecipeAndVibeImportLoader.loadVibeFiles(fromSecurityScopedURL: url)
                    guard !Task.isCancelled else { return }
                    self?.appendImportedVibeFiles(loaded.files, animation: animation)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.presentAlert(
                        title: String(localized: "导入失败"),
                        message: RecipeAndVibeImportLoader.userFacingMessage(for: error)
                    )
                }
            }
        case .failure:
            presentAlert(
                title: String(localized: "导入失败"),
                message: String(localized: "无法打开所选文件")
            )
        }
    }

    func startLoadingPickedCoverImage(
        from item: PhotosPickerItem,
        animation: Animation? = nil,
        onClearPickerItem: @escaping () -> Void
    ) {
        coverLoadTask?.cancel()
        coverLoadTask = Task { [weak self] in
            defer { onClearPickerItem() }
            if let rawData = try? await item.loadTransferable(type: Data.self),
                !rawData.isEmpty,
                let normalized = await ReferenceImageNormalizer.normalizePickedImageData(rawData)
            {
                guard !Task.isCancelled else { return }
                self?.applyOptionalAnimation(animation) {
                    self?.draft.setPickedCoverImageData(normalized)
                }
            } else if !Task.isCancelled {
                self?.presentAlert(
                    title: String(localized: "读取图片失败"),
                    message: String(localized: "所选示例图无法读取或转换，请更换其他图片重试")
                )
            }
        }
    }

    func startLoadingPickedVibeImages(
        from items: [PhotosPickerItem],
        animation: Animation? = nil,
        onClearPickerItems: @escaping () -> Void
    ) {
        vibeLoadTask?.cancel()
        vibeLoadTask = Task { [weak self] in
            defer { onClearPickerItems() }
            guard let self else { return }
            var failedCount = 0
            for item in items {
                guard !Task.isCancelled, self.draft.vibeItems.count < StylePresetDraft.maxVibeAttachmentCount else {
                    break
                }
                if let rawData = try? await item.loadTransferable(type: Data.self),
                    !rawData.isEmpty,
                    let data = await ReferenceImageNormalizer.normalizePickedImageData(rawData)
                {
                    guard !Task.isCancelled else { return }
                    self.applyOptionalAnimation(animation) {
                        self.draft.vibeItems.append(RecipeVibeDraftItem(imageData: data))
                    }
                } else {
                    failedCount += 1
                }
            }
            if !Task.isCancelled && failedCount > 0 {
                self.presentAlert(
                    title: String(localized: "读取图片失败"),
                    message: String(localized: "部分图片无法读取或转换，已自动跳过")
                )
            }
        }
    }

    // MARK: - AI Magic Prompt & Img2Prompt

    func presentCustomInstruction(for target: PromptSegment) -> Bool {
        guard isMagicPromptConfigured else {
            isMagicUnconfiguredAlertPresented = true
            return false
        }
        activeEditorSheet = .customInstruction(target)
        return true
    }

    func loadImg2PromptPickedImage(from item: PhotosPickerItem) {
        let startedAt = ContinuousClock.now
        img2PromptLoadTask?.cancel()
        img2PromptLoadTask = Task { [weak self] in
            guard let self else { return }
            guard let rawData = try? await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
                if !Task.isCancelled {
                    self.presentAlert(
                        title: String(localized: "读取图片失败"),
                        message: String(localized: "无法读取或转换所选图片，请换一张重试")
                    )
                }
                return
            }
            await self.processImg2PromptRawData(rawData, startedAt: startedAt)
            self.img2PromptLoadTask = nil
        }
    }

    func processImg2PromptRawData(_ rawData: Data, startedAt: ContinuousClock.Instant) async {
        guard
            let normalizedData = await ReferenceImageNormalizer.normalizePickedImageData(
                rawData,
                maxPixelDimension: Img2PromptModel.maxImagePixelDimension
            ),
            !normalizedData.isEmpty
        else {
            if !Task.isCancelled {
                presentAlert(
                    title: String(localized: "读取图片失败"),
                    message: String(localized: "无法读取或转换所选图片，请换一张重试")
                )
            }
            return
        }
        // 等待系统相册选择器退场动画收尾，避免真机子 Sheet 弹出被吞
        while isImg2PromptPhotoPickerPresented {
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
        let elapsed = ContinuousClock.now - startedAt
        if elapsed < pickerSettleDuration {
            try? await Task.sleep(for: pickerSettleDuration - elapsed)
        }
        guard !Task.isCancelled else { return }
        let hasPositive = !draft.positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        activeEditorSheet = .img2Prompt(
            Img2PromptRequestContext(
                sourceImageData: normalizedData,
                origin: .recipeEditor,
                hasExistingPositivePrompt: hasPositive,
                isPreNormalized: true
            )
        )
    }

    func handlePostChildSheetDismiss(
        onOpenLLMSettings: (() -> Void)? = nil,
        onOpenAIPromptSettings: (() -> Void)? = nil
    ) {
        guard let outcome = pendingImg2PromptOutcome else { return }
        pendingImg2PromptOutcome = nil
        switch outcome {
        case .applyPrompt(let prompt, let replace):
            if positiveEditorMode == .tags && !positiveTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                commitPositiveTagDraft()
            }
            let previous = draft.positivePrompt
            let updated = Img2PromptModel.mergedPrompt(
                existing: previous,
                incoming: prompt,
                replace: replace
            )
            guard updated != previous else { return }
            magicState = .canUndo(.positive, previousText: previous)
            applyPromptSilently(updated, to: .positive)
            updateSuggestions([], isAnyPromptFieldFocused: false)
            positiveMagicSuccessCount += 1
        case .openLLMSettings:
            onOpenLLMSettings?()
        case .openAIPromptSettings:
            onOpenAIPromptSettings?()
        case .saveAsRecipe:
            break
        }
    }

    func runMagicPrompt(
        _ request: AIPromptExecutionRequest,
        for target: PromptSegment,
        onRestoreFocus: ((PromptSegment) -> Void)? = nil
    ) {
        switch target {
        case .positive:
            if positiveEditorMode == .tags && !positiveTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                commitPositiveTagDraft()
            }
        case .negative:
            if negativeEditorMode == .tags && !negativeTagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                commitNegativeTagDraft()
            }
        }

        let handler: ((String, AIPromptExecutionRequest) async throws -> String)? =
            switch target {
            case .positive: onRunMagicPrompt
            case .negative: onRunNegativeMagicPrompt
            }

        guard isMagicPromptConfigured, let handler else {
            isMagicUnconfiguredAlertPresented = true
            return
        }

        let originalText = promptText(for: target)

        if request.requiresNonEmptyPrompt,
            originalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            presentAlert(
                title: String(localized: "提示"),
                message: APIErrorMessage.message(forLLMError: .emptyPrompt)
            )
            incrementMagicError(for: target)
            return
        }
        var effectiveRequest = request
        if case .customInstruction(let rawInstruction) = request {
            let trimmedInstruction = rawInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedInstruction.isEmpty else {
                presentAlert(
                    title: String(localized: "提示"),
                    message: APIErrorMessage.message(forLLMError: .emptyInstruction)
                )
                incrementMagicError(for: target)
                return
            }
            onRecordCustomInstruction?(trimmedInstruction)
            effectiveRequest = .customInstruction(trimmedInstruction)
        }

        magicTask?.cancel()
        let runToken = UUID()
        magicRunToken = runToken
        magicState = .running(target)
        magicTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.magicRunToken == runToken {
                    if self.magicState == .running(target) {
                        self.magicState = .idle
                    }
                    self.magicTask = nil
                    self.magicRunToken = nil
                }
            }
            do {
                let transformed = try await handler(originalText, effectiveRequest)
                guard !Task.isCancelled, self.magicRunToken == runToken else { return }
                self.magicState = .canUndo(target, previousText: originalText)
                self.applyPromptSilently(transformed, to: target)
                self.updateSuggestions([], isAnyPromptFieldFocused: false)
                self.incrementMagicSuccess(for: target)
                onRestoreFocus?(target)
            } catch LLMError.cancelled {
                // 用户主动取消，不弹报错
            } catch let error as LLMError {
                guard !Task.isCancelled, self.magicRunToken == runToken else { return }
                self.presentAlert(
                    title: String(localized: "提示"),
                    message: APIErrorMessage.message(forLLMError: error)
                )
                self.incrementMagicError(for: target)
            } catch {
                guard !Task.isCancelled, self.magicRunToken == runToken else { return }
                self.presentAlert(
                    title: String(localized: "提示"),
                    message: APIErrorMessage.message(forLLMError: .requestFailed(statusCode: nil))
                )
                self.incrementMagicError(for: target)
            }
        }
    }

    func cancelMagicPrompt() {
        magicRunToken = nil
        magicTask?.cancel()
        magicTask = nil
        if magicState.isRunning {
            magicState = .idle
        }
    }

    func undoMagicPrompt() {
        guard let (target, backup) = magicState.undoPayload else { return }
        applyPromptSilently(backup, to: target)
        magicState = .idle
        updateSuggestions([], isAnyPromptFieldFocused: false)
    }

    func clearMagicUndo() {
        if case .canUndo = magicState {
            magicState = .idle
        }
    }

    private func promptText(for segment: PromptSegment) -> String {
        switch segment {
        case .positive: draft.positivePrompt
        case .negative: draft.negativePrompt
        }
    }

    private func setPromptText(_ text: String, for segment: PromptSegment) {
        switch segment {
        case .positive: draft.positivePrompt = text
        case .negative: draft.negativePrompt = text
        }
    }

    private func applyPromptSilently(_ text: String, to target: PromptSegment) {
        isApplyingMagicUpdate = true
        defer { isApplyingMagicUpdate = false }
        setPromptText(text, for: target)
    }

    private func incrementMagicSuccess(for target: PromptSegment) {
        switch target {
        case .positive:
            positiveMagicSuccessCount += 1
        case .negative:
            negativeMagicSuccessCount += 1
        }
    }

    private func incrementMagicError(for target: PromptSegment) {
        switch target {
        case .positive:
            positiveMagicErrorCount += 1
        case .negative:
            negativeMagicErrorCount += 1
        }
    }

    private func presentAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
    }

    private func applyOptionalAnimation(_ animation: Animation?, _ body: () -> Void) {
        if let animation {
            withAnimation(animation, body)
        } else {
            body()
        }
    }
}
