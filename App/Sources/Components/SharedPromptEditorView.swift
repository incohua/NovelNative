import NovelCore
import SwiftUI

/// 生成页与画风配方编辑器共享的提示词编辑组件：
/// 统一提供文本 / 标签双视图、可点击编辑的双语标签芯片、实时译文对照条、数值权重 `+`/`-`、AI 魔法粒子尘雾、整理与清空。
struct SharedPromptEditorView<LeadingActions: View, TrailingActions: View>: View {
    @Binding var text: String
    @Binding var mode: PromptEditorMode
    @Binding var tagDraft: String
    var focus: FocusState<PromptEditorField?>.Binding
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
    let onAdjustTrailingWeight: (Bool) -> Void
    let onUpdateTag: (Int, String) -> Void
    let onAdjustTagWeight: (Int, Int) -> Void
    let onResetTagWeight: (Int) -> Void
    let onToggleTagDisabled: (Int) -> Void
    let onRemoveTag: (Int) -> Void
    let onMoveTag: (Int, Int) -> Void
    let onFormat: () -> Bool
    let onClear: () -> Void
    var onPasteFromClipboard: (() -> Void)? = nil
    @ViewBuilder let leadingActions: () -> LeadingActions
    @ViewBuilder let trailingActions: () -> TrailingActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var weightFeedbackCount = 0
    @State private var strengthenBounceCount = 0
    @State private var weakenBounceCount = 0
    @State private var formatBounceCount = 0
    @State private var formatSuccessFeedbackCount = 0
    @State private var clearFeedbackCount = 0
    @State private var isActivatingFocus = false
    @State private var isTagPopoverPresented = false
    @State private var focusTransitionTask: Task<Void, Never>?
    @State private var segmentContentOpacity: Double = 1
    @State private var segmentFadeTask: Task<Void, Never>?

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
        return focus.wrappedValue != nil || isActivatingFocus || isMagicRunning || isTagPopoverPresented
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
        VStack(spacing: 0) {
            MagicDustOverlayView(isActive: isMagicRunning) {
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
                    ScrollView {
                        editorInputContent
                            .disabled(isMagicRunning)
                    }
                    .contentShape(.rect)
                    .onTapGesture {
                        guard !isMagicRunning else { return }
                        if !isTagMode {
                            focus.wrappedValue = .text
                        }
                    }
                }
            }

            if isToolbarAreaVisible {
                VStack(spacing: 0) {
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
                    }

                    Divider()

                    editorActionBar
                        .padding(.horizontal, isEmbeddedInForm ? 4 : 10)
                        .padding(.vertical, 6)
                }
                .clipped()
                .transition(toolbarTransition)
            }
        }
        .animation(toolbarAnimation, value: isToolbarAreaVisible)
        .onChange(of: isMagicRunning) { _, running in
            if running {
                focus.wrappedValue = nil
            }
        }
        .onChange(of: focus.wrappedValue) { _, newValue in
            if newValue != nil, isActivatingFocus {
                isActivatingFocus = false
            }
        }
        .onChange(of: segment) { _, _ in
            animateSegmentContentTransition()
        }
        .onDisappear {
            focusTransitionTask?.cancel()
            focusTransitionTask = nil
            segmentFadeTask?.cancel()
            segmentFadeTask = nil
            segmentContentOpacity = 1
            isActivatingFocus = false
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
        return ZStack(alignment: .topLeading) {
            if isTagMode {
                PromptTagListView(
                    prompt: text,
                    placeholder: placeholder,
                    weightStyle: weightStyle,
                    tagCatalog: tagCatalog,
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
                promptTextField
                    .transition(modeSwapTransition)
            }
        }
        .animation(modeSwitchAnimation, value: isTagMode)
        .opacity(segmentContentOpacity)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
    }

    @ViewBuilder
    private var promptTextField: some View {
        let baseField = TextField(placeholder, text: $text, axis: .vertical)
            .font(.body)
            .foregroundStyle(.primary)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused(focus, equals: .text)
            .frame(maxWidth: .infinity, alignment: .topLeading)

        if isEmbeddedInForm {
            baseField.lineLimit(embeddedLineLimit)
        } else {
            baseField.lineLimit(3...)
        }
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
                .focused(focus, equals: .draft)
                .onSubmit {
                    onCommitTagDraft()
                    focus.wrappedValue = .draft
                }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Color(.tertiarySystemFill), in: .capsule)
        .padding(.horizontal, isEmbeddedInForm ? 4 : 10)
        .padding(.bottom, 8)
    }

    private var editorActionBar: some View {
        HStack(spacing: 5) {
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    leadingActions()

                    if showsInlineModeToggle {
                        Button(action: toggleMode) {
                            Image(systemName: isTagMode ? AppSymbols.textMode : AppSymbols.tag)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.primary)
                                .frame(width: 32, height: 32)
                                .background(Color(.tertiarySystemFill), in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(SharedEditorPillButtonStyle(reduceMotion: reduceMotion))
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
                                .frame(width: 32, height: 32)
                                .background(Color.accentColor.opacity(0.14), in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(SharedEditorPillButtonStyle(reduceMotion: reduceMotion))
                        .transition(.opacity)
                        .accessibilityLabel("撤销 AI 修改")
                    }

                    if !isTagMode {
                        weightPill(
                            systemImage: AppSymbols.add,
                            accessibilityLabel: "增强末尾词权重",
                            bounceTrigger: strengthenBounceCount,
                            action: strengthenTrailingToken
                        )
                        .transition(.opacity)

                        weightPill(
                            systemImage: AppSymbols.subtract,
                            accessibilityLabel: "减弱末尾词权重",
                            bounceTrigger: weakenBounceCount,
                            action: weakenTrailingToken
                        )
                        .transition(.opacity)
                    }

                    if let onPasteFromClipboard {
                        Button(action: onPasteFromClipboard) {
                            Image(systemName: AppSymbols.pasteboard)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isMagicRunning ? Color(.tertiaryLabel) : Color.primary)
                                .frame(width: 32, height: 32)
                                .background(Color(.tertiarySystemFill), in: .capsule)
                                .contentShape(.capsule)
                        }
                        .buttonStyle(SharedEditorPillButtonStyle(reduceMotion: reduceMotion))
                        .disabled(isMagicRunning)
                        .accessibilityLabel("粘贴提示词或原图参数")
                        .accessibilityIdentifier(AccessibilityID.Generate.pasteFromClipboardButton)
                    }

                    Button(action: triggerFormatPrompt) {
                        Image(systemName: AppSymbols.formatPrompt)
                            .font(.subheadline.weight(.semibold))
                            .symbolEffect(.bounce, value: formatBounceCount)
                            .foregroundStyle(isPromptEmpty ? Color(.tertiaryLabel) : Color.primary)
                            .frame(width: 32, height: 32)
                            .background(Color(.tertiarySystemFill), in: .capsule)
                            .contentShape(.capsule)
                    }
                    .buttonStyle(SharedEditorPillButtonStyle(reduceMotion: reduceMotion))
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
                                .frame(width: 32, height: 32)
                                .contentShape(.circle)
                        }
                        .buttonStyle(SharedEditorPillButtonStyle(reduceMotion: reduceMotion))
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
                    .frame(width: 32, height: 32)
                    .background(Color.accentColor.opacity(0.14), in: .capsule)
                    .contentShape(.capsule)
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
                    .frame(width: 32, height: 32)
                    .background(Color(.tertiarySystemFill), in: .capsule)
                    .contentShape(.capsule)
            }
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
                .symbolEffect(.bounce, value: bounceTrigger)
                .foregroundStyle(isPromptEmpty ? Color(.tertiaryLabel) : Color.primary)
                .frame(width: 32, height: 32)
                .background(Color(.tertiarySystemFill), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(SharedEditorPillButtonStyle(reduceMotion: reduceMotion))
        .disabled(isPromptEmpty || isMagicRunning)
        .accessibilityLabel(accessibilityLabel)
    }

    private func activateEditor() {
        if isTagMode {
            guard showsToolbarOnlyWhenFocused else { return }
            if !isToolbarAreaVisible {
                isActivatingFocus = true
                scheduleFocusTransfer(to: .draft)
            } else {
                focus.wrappedValue = .draft
            }
        } else {
            focus.wrappedValue = .text
        }
    }

    private func toggleMode() {
        let shouldRestoreFocus = focus.wrappedValue != nil || !showsToolbarOnlyWhenFocused
        onCommitTagDraft()
        let nextMode: PromptEditorMode = isTagMode ? .text : .tags
        let targetField: PromptEditorField = nextMode == .text ? .text : .draft

        if showsToolbarOnlyWhenFocused && (shouldRestoreFocus || isToolbarAreaVisible) {
            isActivatingFocus = true
        }

        withAnimation(modeSwitchAnimation) {
            mode = nextMode
        }

        if shouldRestoreFocus {
            focus.wrappedValue = targetField
            scheduleFocusTransfer(to: targetField)
        } else {
            isActivatingFocus = false
        }
    }

    private func scheduleFocusTransfer(to targetField: PromptEditorField) {
        focusTransitionTask?.cancel()
        focusTransitionTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            if focus.wrappedValue == nil {
                focus.wrappedValue = targetField
            }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            if focus.wrappedValue == nil {
                focus.wrappedValue = targetField
            }
            isActivatingFocus = false
            focusTransitionTask = nil
        }
    }

    private func strengthenTrailingToken() {
        strengthenBounceCount += 1
        weightFeedbackCount += 1
        onAdjustTrailingWeight(true)
    }

    private func weakenTrailingToken() {
        weakenBounceCount += 1
        weightFeedbackCount += 1
        onAdjustTrailingWeight(false)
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

private struct SharedEditorPillButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.92 : 1.0))
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.16),
                value: configuration.isPressed
            )
    }
}

#if DEBUG
    #Preview {
        @Previewable @State var text = "1girl, 1.1::silver hair::, serafuku"
        @Previewable @State var mode: PromptEditorMode = .text
        @Previewable @State var draft = ""
        @Previewable @FocusState var focus: PromptEditorField?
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
            onAdjustTrailingWeight: { strengthen in
                text = PromptTagHelper.adjustingTrailingTokenWeight(in: text, strengthen: strengthen)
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
