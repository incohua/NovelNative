import NovelCore
import SwiftUI
import UIKit

/// AI 看图反推半屏渐进披露确认面板（`.medium` 首屏速览与勾选，上拉 `.large` 展开完整双语标签流）。
struct Img2PromptSheet: View {
    let context: Img2PromptRequestContext
    let onSelectOutcome: (Img2PromptSheetOutcome) -> Void

    @State private var model: Img2PromptModel
    @State private var selectionFeedbackCount = 0
    @State private var copyFeedbackCount = 0
    @State private var analysisSuccessCount = 0
    @State private var analysisErrorCount = 0
    @State private var didCopyRecently = false
    @State private var copyResetTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        context: Img2PromptRequestContext,
        llm: LLMSettingsModel,
        tagCatalog: any TagCatalogQuerying,
        onSelectOutcome: @escaping (Img2PromptSheetOutcome) -> Void
    ) {
        self.context = context
        self.onSelectOutcome = onSelectOutcome
        _model = State(
            initialValue: Img2PromptModel(
                sourceImageData: context.sourceImageData,
                isPreNormalized: context.isPreNormalized,
                llm: llm,
                tagCatalog: tagCatalog
            )
        )
    }

    private var primaryApplyTitle: String {
        context.hasExistingPositivePrompt
            ? String(localized: "追加到正向")
            : String(localized: "填入正向")
    }

    private var allowsSaveAsRecipe: Bool {
        context.origin != .recipeEditor
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    compactHeader

                    Divider()

                    phaseContent
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollIndicators(.hidden)
            .navigationTitle("看图反推")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        model.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    if model.isRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else if !model.availableProfiles.isEmpty {
                        Button("重新反推", systemImage: AppSymbols.refresh) {
                            model.retry()
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier(AccessibilityID.Img2Prompt.retryButton)
                    }
                }
            }
            .safeAreaBar(edge: .bottom) {
                if case .ready = model.phase {
                    bottomActionBar
                }
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            model.startIfNeeded()
        }
        .onChange(of: model.phase) { oldPhase, newPhase in
            if case .ready = newPhase, !isReady(oldPhase) {
                analysisSuccessCount += 1
            } else if case .failed(_, let kind) = newPhase, !oldPhase.isFailed {
                // 未配置模型打开首屏直接呈现引导空态，并未执行异步推理，不播放误导性报错震动
                if !(oldPhase == .idle && kind == .unconfiguredLLM) {
                    analysisErrorCount += 1
                }
            }
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
            model.cancel()
        }
        .sensoryFeedback(.selection, trigger: selectionFeedbackCount)
        .sensoryFeedback(.success, trigger: copyFeedbackCount)
        .sensoryFeedback(.success, trigger: analysisSuccessCount)
        .sensoryFeedback(.error, trigger: analysisErrorCount)
    }

    // MARK: - Compact Header

    private var compactHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            DataImageView(
                data: model.displayThumbnailData,
                contentMode: .fill,
                maxPixelSize: 240
            )
            .frame(
                width: FormAttachmentMetrics.thumbnailWidth,
                height: FormAttachmentMetrics.thumbnailHeight
            )
            .clipShape(
                .rect(
                    cornerRadius: FormAttachmentMetrics.thumbnailCornerRadius,
                    style: .continuous
                )
            )

            VStack(alignment: .leading, spacing: 8) {
                templateSelectorMenu
                modelSelectorControl
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var templateSelectorMenu: some View {
        Menu {
            Section {
                Button {
                    model.selectPreset(nil)
                } label: {
                    selectorRowLabel(
                        title: String(localized: "默认 Danbooru"),
                        isSelected: model.selectedPresetID == nil
                    )
                }

                ForEach(model.img2PromptPresets) { preset in
                    Button {
                        model.selectPreset(preset.id)
                    } label: {
                        selectorRowLabel(
                            title: preset.name,
                            isSelected: model.selectedPresetID == preset.id
                        )
                    }
                }
            }

            Section {
                Button("管理 AI 指令…", systemImage: AppSymbols.settings) {
                    finish(with: .openAIPromptSettings)
                }
            }
        } label: {
            selectorCapsule(
                systemImage: AppSymbols.aiPrompts,
                title: model.activeTemplateTitle
            )
        }
        .menuOrder(.fixed)
        .accessibilityLabel("选择反推模板")
        .accessibilityIdentifier(AccessibilityID.Img2Prompt.templateMenu)
    }

    @ViewBuilder
    private var modelSelectorControl: some View {
        if model.availableProfiles.isEmpty {
            Button {
                finish(with: .openLLMSettings)
            } label: {
                selectorCapsule(
                    systemImage: AppSymbols.llmModel,
                    title: String(localized: "配置 AI 模型")
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.Img2Prompt.modelMenu)
        } else {
            Menu {
                Section {
                    ForEach(model.availableProfiles) { profile in
                        Button {
                            model.selectProfile(profile.id)
                        } label: {
                            selectorRowLabel(
                                title: profile.name,
                                isSelected: profile.id == model.activeProfile?.id
                            )
                        }
                    }
                }

                Section {
                    Button("管理 AI 模型…", systemImage: AppSymbols.settings) {
                        finish(with: .openLLMSettings)
                    }
                }
            } label: {
                selectorCapsule(
                    systemImage: AppSymbols.llmModel,
                    title: model.activeProfile?.name ?? String(localized: "选择模型")
                )
            }
            .menuOrder(.fixed)
            .accessibilityLabel("选择视觉模型")
            .accessibilityIdentifier(AccessibilityID.Img2Prompt.modelMenu)
        }
    }

    private func selectorCapsule(systemImage: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(.secondaryLabel))
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: AppSymbols.chevronDown)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(minHeight: 32)
        .background(Color(.tertiarySystemFill), in: .capsule)
        .contentShape(.capsule)
    }

    @ViewBuilder
    private func selectorRowLabel(title: String, isSelected: Bool) -> some View {
        if isSelected {
            Label(title, systemImage: AppSymbols.copied)
        } else {
            Text(title)
        }
    }

    // MARK: - Phase Content

    @ViewBuilder
    private var phaseContent: some View {
        switch model.phase {
        case .idle:
            Color.clear
                .frame(height: 120)
        case .preparingImage:
            loadingView(title: String(localized: "正在压缩图片…"))
        case .analyzing:
            loadingView(title: String(localized: "正在识别画面标签…"))
        case .calibrating:
            loadingView(title: String(localized: "正在校准词库…"))
        case .failed(let message, let kind):
            errorView(message: message, kind: kind)
        case .ready(let candidates):
            readyTagsView(candidates: candidates)
        }
    }

    private func loadingView(title: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private func errorView(message: String, kind: Img2PromptModel.FailureKind) -> some View {
        VStack(spacing: 14) {
            Image(systemName: AppSymbols.warning)
                .font(.title2)
                .foregroundStyle(.secondary)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                switch kind {
                case .unconfiguredLLM:
                    Button("前往配置 AI 模型") {
                        finish(with: .openLLMSettings)
                    }
                    .buttonStyle(.borderedProminent)
                case .visionNotSupported:
                    if model.availableProfiles.count > 1 {
                        Menu("切换模型") {
                            ForEach(model.availableProfiles) { profile in
                                Button {
                                    model.selectProfile(profile.id)
                                } label: {
                                    selectorRowLabel(
                                        title: profile.name,
                                        isSelected: profile.id == model.activeProfile?.id
                                    )
                                }
                            }
                        }
                        .menuOrder(.fixed)
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("前往配置 AI 模型") {
                            finish(with: .openLLMSettings)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button("重试") {
                        model.retry()
                    }
                    .buttonStyle(.bordered)
                case .general:
                    Button("重试") {
                        model.retry()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func readyTagsView(candidates: [Img2PromptTagCandidate]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("已选 \(model.selectedCandidates.count) / \(candidates.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                filterActionButton(
                    title: String(localized: "全选"),
                    isDisabled: model.isAllSelected
                ) {
                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                        model.selectAll()
                    }
                    selectionFeedbackCount += 1
                }

                if model.hasUnmatchedCandidates && model.hasCatalogMatchedCandidates {
                    filterActionButton(
                        title: String(localized: "仅标准词"),
                        isDisabled: model.isCatalogMatchedOnlySelected
                    ) {
                        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                            model.selectCatalogMatchedOnly()
                        }
                        selectionFeedbackCount += 1
                    }
                }

                filterActionButton(
                    title: String(localized: "清空"),
                    isDisabled: model.selectedCandidates.isEmpty
                ) {
                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                        model.clearSelection()
                    }
                    selectionFeedbackCount += 1
                }
            }

            FlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(candidates) { candidate in
                    Img2PromptTagChipView(
                        candidate: candidate,
                        isSelected: model.selectedTagIDs.contains(candidate.id)
                    ) {
                        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.16)) {
                            model.toggleTag(candidate.id)
                        }
                        selectionFeedbackCount += 1
                    }
                }
            }
        }
    }

    private func filterActionButton(
        title: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.medium))
            .foregroundStyle(isDisabled ? Color(.tertiaryLabel) : Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .contentShape(.rect)
            .buttonStyle(.plain)
            .disabled(isDisabled)
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        ViewThatFits(in: .horizontal) {
            expandedBottomButtons
            compactBottomButtons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var expandedBottomButtons: some View {
        HStack(spacing: 8) {
            Button(action: copySelectedTags) {
                Image(systemName: didCopyRecently ? AppSymbols.copied : AppSymbols.copy)
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 20, minHeight: 20)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(!model.canApply)
            .accessibilityLabel("复制已选标签")
            .accessibilityIdentifier(AccessibilityID.Img2Prompt.copyButton)

            if allowsSaveAsRecipe {
                Button("存为配方", action: saveAsRecipe)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(!model.canApply)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier(AccessibilityID.Img2Prompt.saveAsRecipeButton)
            }

            if context.hasExistingPositivePrompt {
                Button("替换", action: replacePositivePrompt)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(!model.canApply)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier(AccessibilityID.Img2Prompt.replaceButton)
            }

            Spacer(minLength: 0)

            Button(primaryApplyTitle, action: applyPrimaryPositivePrompt)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(!model.canApply)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier(AccessibilityID.Img2Prompt.applyPrimaryButton)
        }
    }

    private var compactBottomButtons: some View {
        HStack(spacing: 8) {
            Menu {
                Button("复制已选标签", systemImage: AppSymbols.copy, action: copySelectedTags)

                if allowsSaveAsRecipe {
                    Button("存为配方…", systemImage: AppSymbols.stylePreset, action: saveAsRecipe)
                }

                if context.hasExistingPositivePrompt {
                    Button("替换正向", systemImage: AppSymbols.refresh, action: replacePositivePrompt)
                }
            } label: {
                Image(systemName: AppSymbols.more)
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 20, minHeight: 20)
            }
            .menuOrder(.fixed)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(!model.canApply)
            .accessibilityLabel("更多操作")

            Spacer(minLength: 0)

            Button(primaryApplyTitle, action: applyPrimaryPositivePrompt)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .disabled(!model.canApply)
                .accessibilityIdentifier(AccessibilityID.Img2Prompt.applyPrimaryButton)
        }
    }

    // MARK: - Actions

    private func applyPrimaryPositivePrompt() {
        let prompt = model.composedPromptString
        guard !prompt.isEmpty else { return }
        finish(with: .applyPrompt(prompt, replace: !context.hasExistingPositivePrompt))
    }

    private func replacePositivePrompt() {
        let prompt = model.composedPromptString
        guard !prompt.isEmpty else { return }
        finish(with: .applyPrompt(prompt, replace: true))
    }

    private func saveAsRecipe() {
        let tags = model.selectedDisplayTags
        guard !tags.isEmpty else { return }
        finish(with: .saveAsRecipe(tags: tags, coverImageData: model.displayThumbnailData))
    }

    private func copySelectedTags() {
        let prompt = model.composedPromptString
        guard !prompt.isEmpty else { return }
        UIPasteboard.general.string = prompt
        copyFeedbackCount += 1
        didCopyRecently = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_500))
            guard !Task.isCancelled else { return }
            didCopyRecently = false
            copyResetTask = nil
        }
    }

    private func finish(with outcome: Img2PromptSheetOutcome) {
        model.cancel()
        onSelectOutcome(outcome)
        dismiss()
    }

    private func isReady(_ phase: Img2PromptModel.Phase) -> Bool {
        if case .ready = phase {
            return true
        }
        return false
    }
}

#if DEBUG
    #Preview {
        let deps = AppDependencies.preview()
        let llm = LLMSettingsModel.preview(dependencies: deps)
        Img2PromptSheet(
            context: Img2PromptRequestContext(
                sourceImageData: Data(),
                origin: .generate,
                hasExistingPositivePrompt: true
            ),
            llm: llm,
            tagCatalog: deps.tagCatalog,
            onSelectOutcome: { _ in }
        )
    }
#endif
