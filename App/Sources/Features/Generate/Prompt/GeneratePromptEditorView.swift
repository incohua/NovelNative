import NovelCore
import SwiftUI

/// 提示词编辑卡片内容（复用 `SharedPromptEditorView` + 质量词 / 负面词预设 / 发送控制）：
/// Compact 嵌在 `GeneratePromptSurfaceView` 的展开卡片里，Regular 直接常驻于右侧编辑栏，不自带背景。
struct GeneratePromptEditorView: View {
    @Bindable var model: GenerateModel
    var focus: FocusState<PromptEditorField?>.Binding
    var showsTrailingSubmitButton = true
    var autoFocusOnAppear = true
    var onPasteFromClipboard: (() -> Void)? = nil
    var onRequestImg2Prompt: (() -> Void)? = nil
    let onFinish: () -> Void
    let onSend: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var qualityFeedbackCount = 0
    @State private var modeFocusTask: Task<Void, Never>?
    @State private var isCustomInstructionSheetPresented = false

    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    private var slotSwapTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.08))
        )
    }

    private var stopRingTransition: AnyTransition {
        if reduceMotion {
            return .opacity.animation(.easeOut(duration: 0.15))
        }
        return .asymmetric(
            insertion: .scale(scale: 0.84)
                .combined(with: .opacity)
                .animation(.snappy(duration: 0.22).delay(0.06)),
            removal: .scale(scale: 0.84)
                .combined(with: .opacity)
                .animation(.easeOut(duration: 0.1))
        )
    }

    private func sendButtonAnimation(isGenerating: Bool) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.15)
        }
        return isGenerating
            ? .easeOut(duration: 0.1)
            : .snappy(duration: 0.22).delay(0.06)
    }

    var body: some View {
        SharedPromptEditorView(
            text: $model.activePromptText,
            mode: $model.promptEditorMode,
            tagDraft: $model.tagDraft,
            focus: focus,
            placeholder: promptPlaceholder,
            weightStyle: model.promptWeightStyle,
            tagCatalog: model.tagCatalog,
            segment: model.activePromptSegment,
            showsInlineModeToggle: false,
            isEmbeddedInForm: false,
            isMagicRunning: model.isRunningMagicPromptForActiveSegment,
            canUndoMagic: model.canUndoMagicPrompt,
            magicSuccessCount: model.magicPromptSuccessCount,
            magicErrorCount: model.magicPromptErrorCount,
            tokenUsage: (
                used: model.estimatedActivePromptTokens,
                limit: model.effectivePromptTokenLimit
            ),
            customPromptPresets: model.settings.llm.textTransformPresets,
            onRunMagic: { request in
                model.runMagicPrompt(request)
            },
            onRequestCustomInstruction: {
                presentCustomInstructionSheet()
            },
            onRequestImg2Prompt: model.activePromptSegment == .positive && onRequestImg2Prompt != nil
                ? {
                    focus.wrappedValue = nil
                    onRequestImg2Prompt?()
                }
                : nil,
            onManageAIPrompts: {
                focus.wrappedValue = nil
                onFinish()
                model.openAIPromptSettingsFromEditor()
            },
            onCancelMagic: model.cancelMagicPrompt,
            onUndoMagic: model.undoMagicPrompt,
            onCommitTagDraft: {
                model.commitTagDraft()
            },
            onAdjustTrailingWeight: { strengthen in
                model.adjustActivePromptWeight(strengthen: strengthen)
            },
            onUpdateTag: { index, newText in
                model.replaceActivePromptTagText(at: index, with: newText)
            },
            onAdjustTagWeight: { index, step in
                model.adjustActivePromptTag(at: index, step: step)
            },
            onResetTagWeight: { index in
                model.resetActivePromptTagWeight(at: index)
            },
            onToggleTagDisabled: { index in
                model.toggleActivePromptTagDisabled(at: index)
            },
            onRemoveTag: { index in
                model.removeActivePromptTag(at: index)
            },
            onMoveTag: { fromIndex, toIndex in
                model.moveActivePromptTag(from: fromIndex, to: toIndex)
            },
            onFormat: model.formatActivePrompt,
            onClear: model.clearActivePrompt,
            onPasteFromClipboard: onPasteFromClipboard,
            leadingActions: {
                ZStack(alignment: .leading) {
                    if model.activePromptSegment == .positive {
                        HStack(spacing: 5) {
                            qualityTogglePill
                            if model.inlineCharacterPromptParseResult != nil {
                                inlineSplitCharactersPill
                            }
                        }
                        .transition(slotSwapTransition)
                    } else {
                        ucPresetMenuPill
                            .transition(slotSwapTransition)
                    }
                }
                .animation(modeSwitchAnimation, value: model.activePromptSegment)
            },
            trailingActions: {
                if showsTrailingSubmitButton {
                    sendOrStopButton
                }
            }
        )
        .alert("未配置 AI 模型", isPresented: $model.isMagicPromptUnconfiguredAlertPresented) {
            Button("前往设置") {
                focus.wrappedValue = nil
                onFinish()
                model.openLLMSettingsFromEditor()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请先在设置中配置 OpenAI 兼容 AI 模型与 API Key。")
        }
        .sheet(isPresented: $isCustomInstructionSheetPresented) {
            CustomAIInstructionSheet(
                recentInstructions: model.settings.llm.recentCustomInstructions,
                onClearRecent: model.settings.llm.clearRecentCustomInstructions
            ) { instruction in
                model.runMagicPrompt(.customInstruction(instruction))
            }
        }
        .onAppear {
            if autoFocusOnAppear {
                focus.wrappedValue = isTagMode ? .draft : .text
            }
            scheduleSuggestions(debounceMilliseconds: 0)
        }
        .onDisappear {
            modeFocusTask?.cancel()
            modeFocusTask = nil
        }
        .onChange(of: model.promptEditorMode) { _, newMode in
            model.commitTagDraft()
            let targetField: PromptEditorField = newMode == .text ? .text : .draft
            if autoFocusOnAppear || focus.wrappedValue != nil {
                focus.wrappedValue = targetField
                scheduleModeFocusTransfer(to: targetField)
            }
            scheduleSuggestions(debounceMilliseconds: 0)
        }
        .onChange(of: model.activePromptText) { _, _ in
            scheduleSuggestions()
        }
        .onChange(of: model.tagDraft) { _, _ in
            scheduleSuggestions()
        }
        .onChange(of: model.activePromptSegment) { _, _ in
            model.tagDraft = ""
            scheduleSuggestions(debounceMilliseconds: 0)
        }
        .onChange(of: model.cooccurrencePackStatus) { _, newStatus in
            if newStatus.isInstalled {
                scheduleSuggestions(debounceMilliseconds: 0)
            }
        }
    }

    private func scheduleSuggestions(debounceMilliseconds: Int = 90) {
        let source = isTagMode ? model.tagDraftContext : model.activePromptText
        model.scheduleTagSuggestions(for: source, debounceMilliseconds: debounceMilliseconds)
    }

    private var isTagMode: Bool {
        model.promptEditorMode == .tags
    }

    private var promptPlaceholder: String {
        if model.activePromptSegment == .negative {
            return String(localized: "输入负向提示词…")
        }
        return String(localized: "输入画面描述或中文标签…")
    }

    private var sendOrStopButton: some View {
        let isGenerating = model.isGenerating
        let canSend = model.canStartGeneration

        return ZStack {
            Button(action: triggerSend) {
                Image(systemName: AppSymbols.submit)
                    .font(.body.weight(.bold))
                    .foregroundStyle(canSend ? .white : Color(.tertiaryLabel))
                    .frame(width: 40, height: 40)
                    .background(
                        canSend ? Color.accentColor : Color(.tertiarySystemFill),
                        in: .circle
                    )
                    .contentShape(Circle().inset(by: -2))
            }
            .buttonStyle(EditorPillButtonStyle(reduceMotion: reduceMotion))
            .disabled(!canSend || isGenerating)
            .opacity(isGenerating ? 0 : 1)
            .scaleEffect(reduceMotion ? 1.0 : (isGenerating ? 0.84 : 1.0))
            .animation(sendButtonAnimation(isGenerating: isGenerating), value: isGenerating)
            .animation(modeSwitchAnimation, value: canSend)
            .allowsHitTesting(!isGenerating)
            .accessibilityHidden(isGenerating)
            .accessibilityLabel("开始生成")

            if isGenerating {
                GenerateEditorStopRingLeaf(model: model, size: 40, action: model.stopGeneration)
                    .transition(stopRingTransition)
            }
        }
        .frame(width: 40, height: 40)
        .contentShape(Circle().inset(by: -2))
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24), value: isGenerating)
    }

    @ViewBuilder
    private var qualityTogglePill: some View {
        let effectivePreset = model.qualityTagPreset.resolved(for: model.selectedModel)
        let isOn = effectivePreset.isEnabled
        if model.selectedModel.isV5Family {
            Menu {
                ForEach([QualityTagPreset.standard, .light, .off], id: \.self) { preset in
                    Toggle(
                        isOn: Binding(
                            get: { effectivePreset == preset },
                            set: { _ in selectQualityPreset(preset) }
                        )
                    ) {
                        Text(NovelParameterLabels.qualityTagPresetTitle(preset))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: AppSymbols.sparkleSingle)
                        .font(.caption.weight(.semibold))
                        .symbolEffect(.bounce, value: qualityFeedbackCount)
                    Text(effectivePreset == .light ? "轻量" : "质量词")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                    Image(systemName: AppSymbols.chevronDown)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isOn ? Color.accentColor.opacity(0.8) : Color(.secondaryLabel))
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(isOn ? Color.accentColor : Color(.secondaryLabel))
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(
                    isOn ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                    in: .capsule
                )
                .contentShape(.capsule)
                .animation(modeSwitchAnimation, value: effectivePreset)
            }
            .menuOrder(.fixed)
            .layoutPriority(1)
            .accessibilityLabel("自动质量词，\(NovelParameterLabels.qualityTagPresetTitle(effectivePreset))")
        } else {
            Button(action: toggleQuality) {
                HStack(spacing: 4) {
                    Image(systemName: AppSymbols.sparkleSingle)
                        .font(.caption.weight(.semibold))
                        .symbolEffect(.bounce, value: qualityFeedbackCount)
                    Text("质量词")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(isOn ? Color.accentColor : Color(.secondaryLabel))
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(
                    isOn ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                    in: .capsule
                )
                .contentShape(.capsule)
                .animation(modeSwitchAnimation, value: isOn)
            }
            .buttonStyle(EditorPillButtonStyle(reduceMotion: reduceMotion))
            .layoutPriority(1)
            .accessibilityLabel(isOn ? "自动质量词，已开启" : "自动质量词，已关闭")
        }
    }

    private var ucPresetMenuPill: some View {
        let isForcedHeavy = model.selectedModel.isV5Medium
        let activePreset: UndesiredContentPreset = isForcedHeavy ? .heavy : model.ucPreset
        let isActive = activePreset != .none

        return Menu {
            ForEach(UndesiredContentPreset.allCases, id: \.self) { preset in
                Toggle(
                    isOn: Binding(
                        get: { model.ucPreset == preset },
                        set: { _ in model.ucPreset = preset }
                    )
                ) {
                    Label(
                        NovelParameterLabels.ucPresetTitle(preset),
                        systemImage: preset == .none ? AppSymbols.ucNone : AppSymbols.ucActive
                    )
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isActive ? AppSymbols.ucActive : AppSymbols.ucNone)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isActive ? Color.accentColor : Color(.secondaryLabel))
                Text(NovelParameterLabels.ucPresetTitle(activePreset))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                if !isForcedHeavy {
                    Image(systemName: AppSymbols.chevronDown)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isActive ? Color.accentColor.opacity(0.8) : Color(.secondaryLabel))
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                isActive ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                in: .capsule
            )
        }
        .menuOrder(.fixed)
        .layoutPriority(1)
        .disabled(isForcedHeavy)
        .accessibilityLabel("负面词预设，\(NovelParameterLabels.ucPresetTitle(activePreset))")
    }

    private func toggleQuality() {
        withAnimation(modeSwitchAnimation) {
            model.qualityToggle.toggle()
        }
        qualityFeedbackCount += 1
    }

    private func selectQualityPreset(_ preset: QualityTagPreset) {
        withAnimation(modeSwitchAnimation) {
            model.qualityTagPreset = preset
        }
        qualityFeedbackCount += 1
    }

    private var inlineSplitCharactersPill: some View {
        Button {
            if model.convertInlineCharactersToStructured() {
                focus.wrappedValue = nil
                onFinish()
                model.activeSheet = .multiCharacter
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: AppSymbols.characters)
                    .font(.caption.weight(.semibold))
                Text("拆角色")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(Color.accentColor.opacity(0.14), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(EditorPillButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel("将行内竖线语法转为结构化多角色")
    }

    private func presentCustomInstructionSheet() {
        guard model.settings.llm.hasConfiguredActiveLLM else {
            model.isMagicPromptUnconfiguredAlertPresented = true
            return
        }
        focus.wrappedValue = nil
        isCustomInstructionSheetPresented = true
    }

    private func triggerSend() {
        focus.wrappedValue = nil
        onSend()
    }

    private func scheduleModeFocusTransfer(to targetField: PromptEditorField) {
        let requiresPromptEditing = autoFocusOnAppear
        modeFocusTask?.cancel()
        modeFocusTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled, !requiresPromptEditing || model.isPromptEditing else { return }
            if focus.wrappedValue == nil {
                focus.wrappedValue = targetField
            }
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled, !requiresPromptEditing || model.isPromptEditing else { return }
            if focus.wrappedValue == nil {
                focus.wrappedValue = targetField
            }
            modeFocusTask = nil
        }
    }
}

/// 提示词「文本 / 标签」视图切换按钮：Compact 编辑态顶栏与 Regular 编辑栏顶部唯一共用。
struct GeneratePromptModeToggleButton: View {
    @Bindable var model: GenerateModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    var body: some View {
        Button(
            model.promptEditorMode == .text ? "标签视图" : "文本视图",
            systemImage: model.promptEditorMode == .text ? AppSymbols.tag : AppSymbols.textMode,
            action: toggleMode
        )
        .labelStyle(.iconOnly)
        .accessibilityIdentifier(AccessibilityID.Generate.editorModeToggleButton)
    }

    private func toggleMode() {
        model.commitTagDraft()
        withAnimation(modeSwitchAnimation) {
            model.promptEditorMode = model.promptEditorMode == .text ? .tags : .text
        }
    }
}

/// 提示词「正向 / 负向」分段器：Compact 编辑态顶栏与 Regular 编辑栏顶部唯一共用。
struct GeneratePromptSegmentPicker: View {
    @Bindable var model: GenerateModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    var body: some View {
        Picker(
            "提示词分段",
            selection: Binding(
                get: { model.activePromptSegment },
                set: { selectSegment($0) }
            )
        ) {
            Text("正向").tag(PromptSegment.positive)
            Text("负向").tag(PromptSegment.negative)
        }
        .pickerStyle(.segmented)
    }

    private func selectSegment(_ segment: PromptSegment) {
        guard model.activePromptSegment != segment else { return }
        model.commitTagDraft()
        withAnimation(modeSwitchAnimation) {
            model.activePromptSegment = segment
        }
    }
}

/// 提示词卡片首行轻量模式条（正/负向轻胶囊 + 右侧文本/标签切钮），避免与顶栏分段器形成双分段叠罗汉。
struct GeneratePromptModeControls: View {
    @Bindable var model: GenerateModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    var body: some View {
        HStack(spacing: 6) {
            segmentPill("正向", segment: .positive)
            segmentPill("负向", segment: .negative)

            Spacer(minLength: 8)

            GeneratePromptModeToggleButton(model: model)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 32, height: 32)
                .background(Color(.tertiarySystemFill), in: .capsule)
                .buttonStyle(.plain)
        }
    }

    private func segmentPill(_ title: LocalizedStringKey, segment: PromptSegment) -> some View {
        let isSelected = model.activePromptSegment == segment
        return Button {
            selectSegment(segment)
        } label: {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.accentColor : Color(.secondaryLabel))
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    isSelected ? Color.accentColor.opacity(0.14) : Color.clear,
                    in: .capsule
                )
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectSegment(_ segment: PromptSegment) {
        guard model.activePromptSegment != segment else { return }
        model.commitTagDraft()
        withAnimation(modeSwitchAnimation) {
            model.activePromptSegment = segment
        }
    }
}

private struct GenerateEditorStopRingLeaf: View {
    let model: GenerateModel
    let size: CGFloat
    let action: () -> Void

    private var generationProgress: Double? {
        guard case .generating(let batch) = model.phase else { return nil }
        let expectedSteps = model.selectedModel.isV5Medium ? 14 : max(1, model.steps)
        return batch.estimatedProgress(totalSteps: expectedSteps)
    }

    var body: some View {
        GenerateStopRingButton(
            progress: generationProgress,
            size: size,
            action: action
        )
    }
}

private struct EditorPillButtonStyle: ButtonStyle {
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
        @Previewable @FocusState var focus: PromptEditorField?
        let model = GenerateModel.preview()
        model.positivePrompt = "1girl, silver hair, serafuku"
        return GeneratePromptEditorView(model: model, focus: $focus, onFinish: {}, onSend: {})
            .background(Color(.secondarySystemGroupedBackground))
    }
#endif
