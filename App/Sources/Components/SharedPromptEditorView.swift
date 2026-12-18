import NovelCore
import SwiftUI
import UIKit

/// 生成页与画风配方编辑器共享的提示词编辑组件：
/// 统一提供 TextKit 2 语法着色文本视图 / UIKit 拖拽标签视图、可点击编辑的双语标签芯片、实时译文对照条、数值权重 `+`/`-`、AI 魔法粒子尘雾、整理与清空。
struct SharedPromptEditorView<LeadingActions: View, TrailingActions: View>: View {
    @Binding var text: String
    @Binding var mode: PromptEditorMode
    @Binding var tagDraft: String
    @Binding var focus: PromptEditorField?
    let placeholder: String
    let weightStyle: PromptWeightStyle
    let tagCatalog: any TagCatalogQuerying
    var segment: PromptSegment = .positive
    var showsInlineModeToggle = false
    var isEmbeddedInForm = false
    var showsToolbarOnlyWhenFocused = false
    var embeddedMinHeight: CGFloat = 96
    var embeddedLineLimit: ClosedRange<Int> = 3...8
    var isMagicRunning = false
    var canUndoMagic = false
    var magicPreviousText: String? = nil
    var magicSuccessCount = 0
    var magicErrorCount = 0
    var tokenUsage: (used: Int, limit: Int)? = nil
    var customPromptPresets: [AIPromptPreset] = []
    var onRunMagic: ((AIPromptExecutionRequest) -> Void)?
    var onRequestCustomInstruction: (() -> Void)?
    var onRequestImg2Prompt: (() -> Void)?
    var onManageAIPrompts: (() -> Void)?
    var onCancelMagic: (() -> Void)?
    var onUndoMagic: (() -> Void)?
    let onCommitTagDraft: () -> Void
    let onAdjustWeight: (Bool, Range<Int>?) -> Range<Int>?
    let onUpdateTag: (Int, String) -> Void
    let onAdjustTagWeight: (Int, Int) -> Void
    let onResetTagWeight: (Int) -> Void
    let onToggleTagDisabled: (Int) -> Void
    let onRemoveTag: (Int) -> Void
    let onMoveTag: (Int, Int) -> Void
    let onFormat: () -> Bool
    let onClear: () -> Void
    var onPasteFromClipboard: (() -> Void)? = nil
    var selectionTracker: PromptSelectionTracker? = nil
    var externalProgrammaticSelection: Binding<Range<Int>?>? = nil
    @ViewBuilder let leadingActions: () -> LeadingActions
    @ViewBuilder let trailingActions: () -> TrailingActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isDraftFocused: Bool
    @State private var weightFeedbackCount = 0
    @State private var strengthenBounceCount = 0
    @State private var weakenBounceCount = 0
    @State private var formatBounceCount = 0
    @State private var formatSuccessFeedbackCount = 0
    @State private var clearFeedbackCount = 0
    @State private var isTagPopoverPresented = false
    @State private var segmentContentOpacity: Double = 1
    @State private var segmentFadeTask: Task<Void, Never>?
    @State private var localSelectionTracker = PromptSelectionTracker()
    @State private var localPendingProgrammaticSelection: Range<Int>?
    @State private var diffCache = PromptDiffCache()

    private var activeSelectionTracker: PromptSelectionTracker {
        selectionTracker ?? localSelectionTracker
    }

    private var activeProgrammaticSelectionBinding: Binding<Range<Int>?> {
        externalProgrammaticSelection ?? $localPendingProgrammaticSelection
    }

    private var isTagMode: Bool {
        mode == .tags
    }

    private var isPromptEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isToolbarAreaVisible: Bool {
        if !showsToolbarOnlyWhenFocused {
            return true
        }
        return focus != nil || isMagicRunning || isTagPopoverPresented
    }

    private var toolbarAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    private var modeSwapTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.08))
        )
    }

    private var toolbarTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .move(edge: .top)),
            removal: .opacity
        )
    }

    var body: some View {
        let magicDiff: PromptDiffSummary? = {
            guard canUndoMagic, let magicPreviousText else { return nil }
            let computed = diffCache.diff(from: magicPreviousText, to: text)
            return computed.hasChanges ? computed : nil
        }()

        return VStack(spacing: 0) {
            MagicDustOverlayView(isActive: isMagicRunning, revealTrigger: magicSuccessCount) {
                if isEmbeddedInForm {
                    editorInputContent
                        .disabled(isMagicRunning)
                        .frame(minHeight: embeddedMinHeight, alignment: .topLeading)
                        .contentShape(.rect)
                        .onTapGesture {
                            guard !isMagicRunning else { return }
                            activateEditor()
                        }
                } else {
                    editorInputContent
                        .disabled(isMagicRunning)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }

            if isToolbarAreaVisible {
                VStack(spacing: 0) {
                    if let magicDiff {
                        PromptMagicDiffStripView(
                            diff: magicDiff,
                            horizontalPadding: isEmbeddedInForm ? 4 : 12,
                            onUndo: onUndoMagic
                        )
                        .transition(toolbarTransition)
                    }

                    ZStack(alignment: .bottom) {
                        if isTagMode {
                            tagDraftRow
                                .disabled(isMagicRunning)
                                .transition(modeSwapTransition)
                        } else {
                            PromptTranslationStripView(
                                prompt: text,
                                tagCatalog: tagCatalog,
                                horizontalPadding: isEmbeddedInForm ? 4 : 12
                            )
                            .transition(modeSwapTransition)
                        }
                    }
                    .animation(modeSwitchAnimation, value: isTagMode)

                    if let tokenUsage {
                        PromptTokenMeterView(
                            usedTokens: tokenUsage.used,
                            maxTokens: tokenUsage.limit
                        )
                        .equatable()
                        .padding(.horizontal, isEmbeddedInForm ? 4 : 12)
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                        .transition(toolbarTransition)
                    }

                    Divider()

                    editorActionBar
                        .padding(.horizontal, isEmbeddedInForm ? 4 : 10)
                        .padding(.vertical, 6)
                }
                .clipped()
                .animation(toolbarAnimation, value: magicDiff != nil)
                .animation(toolbarAnimation, value: tokenUsage != nil)
                .transition(toolbarTransition)
            }
        }
        .animation(toolbarAnimation, value: isToolbarAreaVisible)
        .onChange(of: isMagicRunning) { _, running in
            if running {
                focus = nil
            }
        }
        .onChange(of: focus) { _, newValue in
            let wantsDraft = newValue == .draft
            if isDraftFocused != wantsDraft {
                isDraftFocused = wantsDraft
            }
        }
        .onChange(of: isDraftFocused) { _, focused in
            if focused {
                if focus != .draft {
                    focus = .draft
                }
            } else if focus == .draft {
                focus = nil
            }
        }
        .onChange(of: segment) { _, _ in
            activeSelectionTracker.clear()
            activeProgrammaticSelectionBinding.wrappedValue = nil
            animateSegmentContentTransition()
        }
        .onChange(of: isTagMode) { _, _ in
            activeSelectionTracker.clear()
            activeProgrammaticSelectionBinding.wrappedValue = nil
        }
        .onDisappear {
            segmentFadeTask?.cancel()
            segmentFadeTask = nil
            segmentContentOpacity = 1
            isTagPopoverPresented = false
        }
        .sensoryFeedback(.success, trigger: formatSuccessFeedbackCount)
        .sensoryFeedback(.impact(weight: .light), trigger: weightFeedbackCount)
        .sensoryFeedback(.impact(weight: .light), trigger: clearFeedbackCount)
        .sensoryFeedback(.success, trigger: magicSuccessCount)
        .sensoryFeedback(.error, trigger: magicErrorCount)
    }

    private var editorInputContent: some View {
        let horizontalPadding: CGFloat = isEmbeddedInForm ? 4 : 16
        let verticalPadding: CGFloat = isEmbeddedInForm ? 10 : 16
        let contentInsets = UIEdgeInsets(
            top: verticalPadding,
            left: horizontalPadding,
            bottom: verticalPadding,
            right: horizontalPadding
        )
        return ZStack(alignment: .topLeading) {
            if isTagMode {
                PromptTagListView(
                    prompt: text,
                    placeholder: placeholder,
                    weightStyle: weightStyle,
                    tagCatalog: tagCatalog,
                    isEmbeddedInForm: isEmbeddedInForm,
                    contentInsets: contentInsets,
                    onUpdateTag: onUpdateTag,
                    onAdjustWeight: onAdjustTagWeight,
                    onResetWeight: onResetTagWeight,
                    onToggleDisabled: onToggleTagDisabled,
                    onRemoveTag: onRemoveTag,
                    onMoveTag: onMoveTag,
                    onPopoverPresentedChange: { isPresented in
                        isTagPopoverPresented = isPresented
                    }
                )
                .transition(modeSwapTransition)
            } else {
                PromptTextView(
                    text: $text,
                    placeholder: placeholder,
                    isFocused: focus == .text,
                    isDisabled: isMagicRunning,
                    isEmbeddedInForm: isEmbeddedInForm,
                    embeddedMinHeight: embeddedMinHeight,
                    embeddedMaxLines: embeddedLineLimit.upperBound,
                    contentInsets: contentInsets,
                    selectionTracker: activeSelectionTracker,
                    pendingProgrammaticSelection: activeProgrammaticSelectionBinding,
                    onFocusChange: { focused in
                        if focused {
                            if focus != .text {
                                focus = .text
                            }
                        } else if focus == .text {
                            focus = nil
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: isEmbeddedInForm ? nil : .infinity, alignment: .topLeading)
                .transition(modeSwapTransition)
            }
        }
        .animation(modeSwitchAnimation, value: isTagMode)
        .opacity(segmentContentOpacity)
    }

    private var tagDraftRow: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbols.add)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))

            TextField("添加标签…", text: $tagDraft)
                .font(.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($isDraftFocused)
                .onAppear {
                    if focus == .draft {
                        isDraftFocused = true
                    }
                }
                .onSubmit {
                    onCommitTagDraft()
                    focus = .draft
                    isDraftFocused = true
                }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Color(.tertiarySystemFill), in: .capsule)
        .padding(.horizontal, isEmbeddedInForm ? 4 : 10)
        .padding(.bottom, 8)
    }

    private var editorActionBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    leadingActions()

                    if showsInlineModeToggle {
                        Button(action: toggleMode) {
                            Image(systemName: isTagMode ? AppSymbols.textMode : AppSymbols.tag)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.primary)
                                .frame(width: 36, height: 36)
                                .background(Color(.tertiarySystemFill), in: .capsule)
                                .contentShape(.capsule.inset(by: -4))
                        }
                        .buttonStyle(AppPressButtonStyle.pill)
                        .accessibilityLabel(isTagMode ? "切换文本视图" : "切换标签视图")
                    }

                    if onRunMagic != nil {
                        magicPromptControl
                    }

                    if canUndoMagic, let onUndoMagic {
                        Button(action: onUndoMagic) {
                            Image(systemName: AppSymbols.undo)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 36, height: 36)
                                .background(Color.accentColor.opacity(0.14), in: .capsule)
                                .contentShape(.capsule.inset(by: -4))
                        }
                        .buttonStyle(AppPressButtonStyle.pill)
                        .transition(.opacity)
                        .accessibilityLabel("撤销 AI 修改")
                    }

                    if !isTagMode {
                        weightPill(
                            systemImage: AppSymbols.add,
                            accessibilityLabel: "增强当前词权重",
                            bounceTrigger: strengthenBounceCount,
                            action: strengthenFocusedToken
                        )
                        .transition(.opacity)

                        weightPill(
                            systemImage: AppSymbols.subtract,
                            accessibilityLabel: "减弱当前词权重",
                            bounceTrigger: weakenBounceCount,
                            action: weakenFocusedToken
                        )
                        .transition(.opacity)
                    }

                    if let onPasteFromClipboard {
                        Button(action: onPasteFromClipboard) {
                            Image(systemName: AppSymbols.pasteboard)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isMagicRunning ? Color(.tertiaryLabel) : Color.primary)
                                .frame(width: 36, height: 36)
                                .background(Color(.tertiarySystemFill), in: .capsule)
                                .contentShape(.capsule.inset(by: -4))
                        }
                        .buttonStyle(AppPressButtonStyle.pill)
                        .disabled(isMagicRunning)
                        .accessibilityLabel("粘贴提示词或原图参数")
                        .accessibilityIdentifier(AccessibilityID.Generate.pasteFromClipboardButton)
                    }

                    Button(action: triggerFormatPrompt) {
                        Image(systemName: AppSymbols.formatPrompt)
                            .font(.subheadline.weight(.semibold))
                            .symbolEffect(.bounce, value: reduceMotion ? 0 : formatBounceCount)
                            .foregroundStyle(isPromptEmpty ? Color(.tertiaryLabel) : Color.primary)
                            .frame(width: 36, height: 36)
                            .background(Color(.tertiarySystemFill), in: .capsule)
                            .contentShape(.capsule.inset(by: -4))
                    }
                    .buttonStyle(AppPressButtonStyle.pill)
                    .disabled(isPromptEmpty || isMagicRunning)
                    .accessibilityLabel("按 NovelAI 格式整理提示词")

                    if !isPromptEmpty, !isMagicRunning {
                        Button {
                            clearFeedbackCount += 1
                            onClear()
                        } label: {
                            Image(systemName: AppSymbols.clearCircle)
                                .font(.subheadline)
                                .foregroundStyle(Color(.secondaryLabel))
                                .frame(width: 36, height: 36)
                                .contentShape(.circle.inset(by: -4))
                        }
                        .buttonStyle(AppPressButtonStyle.pill)
                        .transition(.opacity)
                        .accessibilityLabel("清空提示词")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingActions()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var magicPromptControl: some View {
        if isMagicRunning {
            Button {
                onCancelMagic?()
            } label: {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.14), in: .capsule)
                    .contentShape(.capsule.inset(by: -4))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消 AI 提示词处理")
        } else if let onRunMagic {
            Menu {
                Section {
                    Button("生成提示词", systemImage: AppSymbols.sparkles) {
                        onRunMagic(.builtIn(.generate))
                    }
                    Button("修正与润色", systemImage: AppSymbols.magicPrompt) {
                        onRunMagic(.builtIn(.refine))
                    }
                    Button("精简去重", systemImage: AppSymbols.cut) {
                        onRunMagic(.builtIn(.simplify))
                    }
                }

                if onRequestCustomInstruction != nil || onRequestImg2Prompt != nil || !customPromptPresets.isEmpty {
                    Section {
                        if let onRequestCustomInstruction {
                            Button("自定义指令…", systemImage: AppSymbols.customInstruction) {
                                onRequestCustomInstruction()
                            }
                        }

                        if let onRequestImg2Prompt {
                            Button("看图反推…", systemImage: AppSymbols.img2Prompt) {
                                onRequestImg2Prompt()
                            }
                        }

                        if customPromptPresets.count <= 5 {
                            ForEach(customPromptPresets) { preset in
                                Button(preset.name, systemImage: AppSymbols.aiPrompts) {
                                    onRunMagic(.preset(preset))
                                }
                            }
                        } else {
                            Menu("自定义预设", systemImage: AppSymbols.aiPrompts) {
                                ForEach(customPromptPresets) { preset in
                                    Button(preset.name, systemImage: AppSymbols.aiPrompts) {
                                        onRunMagic(.preset(preset))
                                    }
                                }
                            }
                        }
                    }
                }

                if let onManageAIPrompts {
                    Section {
                        Button("管理 AI 指令…", systemImage: AppSymbols.settings) {
                            onManageAIPrompts()
                        }
                    }
                }
            } label: {
                Image(systemName: AppSymbols.magicPrompt)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 36, height: 36)
                    .background(Color(.tertiarySystemFill), in: .capsule)
                    .contentShape(.capsule.inset(by: -4))
            }
            .frame(width: 36, height: 36)
            .contentShape(.capsule.inset(by: -4))
            .menuOrder(.fixed)
            .accessibilityLabel("AI 提示词魔法工具")
        }
    }

    private func weightPill(
        systemImage: String,
        accessibilityLabel: LocalizedStringKey,
        bounceTrigger: Int,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .symbolEffect(.bounce, value: reduceMotion ? 0 : bounceTrigger)
                .foregroundStyle(isPromptEmpty ? Color(.tertiaryLabel) : Color.primary)
                .frame(width: 36, height: 36)
                .background(Color(.tertiarySystemFill), in: .capsule)
                .contentShape(.capsule.inset(by: -4))
        }
        .buttonStyle(AppPressButtonStyle.pill)
        .disabled(isPromptEmpty || isMagicRunning)
        .accessibilityLabel(accessibilityLabel)
    }

    private func activateEditor() {
        if isTagMode {
            guard showsToolbarOnlyWhenFocused else { return }
            focus = .draft
        } else {
            focus = .text
        }
    }

    private func toggleMode() {
        let shouldRestoreFocus = focus != nil || !showsToolbarOnlyWhenFocused
        onCommitTagDraft()
        let nextMode: PromptEditorMode = isTagMode ? .text : .tags
        let targetField: PromptEditorField = nextMode == .text ? .text : .draft

        withAnimation(modeSwitchAnimation) {
            mode = nextMode
        }

        if shouldRestoreFocus {
            focus = targetField
        }
    }

    private func strengthenFocusedToken() {
        strengthenBounceCount += 1
        weightFeedbackCount += 1
        adjustWeightAtCurrentSelection(strengthen: true)
    }

    private func weakenFocusedToken() {
        weakenBounceCount += 1
        weightFeedbackCount += 1
        adjustWeightAtCurrentSelection(strengthen: false)
    }

    private func adjustWeightAtCurrentSelection(strengthen: Bool) {
        let computedOffsets = activeSelectionTracker.characterOffsets(in: text)
        let currentOffsets: Range<Int>?
        if let computedOffsets, computedOffsets.upperBound <= text.count {
            currentOffsets = computedOffsets
        } else {
            currentOffsets = nil
        }

        let updatedOffsets = onAdjustWeight(strengthen, currentOffsets)
        if let updatedOffsets {
            activeSelectionTracker.setCharacterOffsets(updatedOffsets, in: text)
            activeProgrammaticSelectionBinding.wrappedValue = updatedOffsets
        }
    }

    private func animateSegmentContentTransition() {
        // 严禁对文本输入框附加 `.id(segment)` 以免重建 TextField 导致键盘闪烁重弹；
        // 仅做短促的透明度淡入过渡，同时保持 `@FocusState` 稳定不断连。
        segmentFadeTask?.cancel()
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            segmentContentOpacity = 0.15
        }
        let duration = reduceMotion ? 0.15 : 0.18
        segmentFadeTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: duration)) {
                segmentContentOpacity = 1
            }
            segmentFadeTask = nil
        }
    }

    private func triggerFormatPrompt() {
        formatBounceCount += 1
        if onFormat() {
            formatSuccessFeedbackCount += 1
        }
    }
}

@MainActor
private final class PromptDiffCache {
    private var lastPrevious: String?
    private var lastCurrent: String?
    private var cachedSummary: PromptDiffSummary?

    func diff(from previous: String, to current: String) -> PromptDiffSummary {
        if lastPrevious == previous, lastCurrent == current, let cachedSummary {
            return cachedSummary
        }
        let computed = PromptDiffSummary.compute(from: previous, to: current)
        lastPrevious = previous
        lastCurrent = current
        cachedSummary = computed
        return computed
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var text = "1girl, 1.1::silver hair::, serafuku"
        @Previewable @State var mode: PromptEditorMode = .text
        @Previewable @State var draft = ""
        @Previewable @State var focus: PromptEditorField?
        SharedPromptEditorView(
            text: $text,
            mode: $mode,
            tagDraft: $draft,
            focus: $focus,
            placeholder: "输入画风提示词…",
            weightStyle: .numeric(allowsNegative: true),
            tagCatalog: InMemoryTagCatalogRepository.previewSample(),
            showsInlineModeToggle: true,
            isEmbeddedInForm: true,
            onCommitTagDraft: {},
            onAdjustWeight: { strengthen, selection in
                guard
                    let result = PromptTagHelper.adjustingTokenWeight(
                        in: text,
                        selection: selection,
                        strengthen: strengthen
                    )
                else {
                    return nil
                }
                text = result.text
                return result.selection
            },
            onUpdateTag: { _, _ in },
            onAdjustTagWeight: { _, _ in },
            onResetTagWeight: { _ in },
            onToggleTagDisabled: { index in
                if let updated = PromptTagEditor.togglingDisabled(text, tokenAt: index) {
                    text = updated
                }
            },
            onRemoveTag: { _ in },
            onMoveTag: { fromIndex, toIndex in
                if let updated = PromptTagEditor.moving(text, tokenAt: fromIndex, to: toIndex) {
                    text = updated
                }
            },
            onFormat: {
                let formatted = PromptTagHelper.formatPrompt(text)
                let changed = formatted != text
                text = formatted
                return changed
            },
            onClear: { text = "" },
            leadingActions: { EmptyView() },
            trailingActions: { EmptyView() }
        )
        .padding()
    }
#endif
