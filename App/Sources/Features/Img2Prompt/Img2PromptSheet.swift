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

    private var phaseTransitionKey: Int {
        switch model.phase {
        case .idle: 0
        case .preparingImage: 1
        case .analyzing: 2
        case .calibrating: 3
        case .failed: 4
        case .ready: 5
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                compactHeaderSection
                phaseSection
            }
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: phaseTransitionKey)
            .navigationTitle("看图反推")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        model.cancel()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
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
                Group {
                    if case .ready = model.phase {
                        bottomActionBar
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .move(edge: .bottom).combined(with: .opacity)
                            )
                    }
                }
                .animation(AppMotion.snappy(reduceMotion: reduceMotion), value: phaseTransitionKey == 5)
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

    // MARK: - Header & Selectors

    private var compactHeaderSection: some View {
        Section {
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

                VStack(alignment: .leading, spacing: 4) {
                    Text(model.activeTemplateTitle)
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)

                    Text(model.activeProfile?.name ?? String(localized: "未配置视觉模型"))
                        .font(.subheadline)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 2)

            templateSelectorRow
            modelSelectorRow
        }
    }

    private var templateSelectorRow: some View {
        LabeledContent("反推模板") {
            Menu {
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { model.selectedPresetID == nil },
                            set: { _ in model.selectPreset(nil) }
                        )
                    ) {
                        Text("默认 Danbooru")
                    }

                    ForEach(model.img2PromptPresets) { preset in
                        Toggle(
                            isOn: Binding(
                                get: { model.selectedPresetID == preset.id },
                                set: { _ in model.selectPreset(preset.id) }
                            )
                        ) {
                            Text(preset.name)
                        }
                    }
                }

                Section {
                    Button("管理 AI 指令…", systemImage: AppSymbols.settings) {
                        finish(with: .openAIPromptSettings)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(model.activeTemplateTitle)
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                    Image(systemName: AppSymbols.chevronUpDown)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
            }
            .menuOrder(.fixed)
            .accessibilityLabel("选择反推模板")
            .accessibilityIdentifier(AccessibilityID.Img2Prompt.templateMenu)
        }
    }

    @ViewBuilder
    private var modelSelectorRow: some View {
        if model.availableProfiles.isEmpty {
            Button {
                finish(with: .openLLMSettings)
            } label: {
                LabeledContent("视觉模型") {
                    Text("前往配置")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.Img2Prompt.modelMenu)
        } else {
            LabeledContent("视觉模型") {
                Menu {
                    Section {
                        ForEach(model.availableProfiles) { profile in
                            Toggle(
                                isOn: Binding(
                                    get: { profile.id == model.activeProfile?.id },
                                    set: { _ in model.selectProfile(profile.id) }
                                )
                            ) {
                                Text(profile.name)
                            }
                        }
                    }

                    Section {
                        Button("管理 AI 模型…", systemImage: AppSymbols.settings) {
                            finish(with: .openLLMSettings)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(model.activeProfile?.name ?? String(localized: "选择模型"))
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(1)
                        Image(systemName: AppSymbols.chevronUpDown)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                }
                .menuOrder(.fixed)
                .accessibilityLabel("选择视觉模型")
                .accessibilityIdentifier(AccessibilityID.Img2Prompt.modelMenu)
            }
        }
    }

    // MARK: - Phase Content

    @ViewBuilder
    private var phaseSection: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .preparingImage:
            loadingSection(title: String(localized: "正在压缩图片…"))
        case .analyzing:
            loadingSection(title: String(localized: "正在识别画面标签…"))
        case .calibrating:
            loadingSection(title: String(localized: "正在校准词库…"))
        case .failed(let message, let kind):
            errorSection(message: message, kind: kind)
        case .ready(let candidates):
            readyTagsSection(candidates: candidates)
        }
    }

    private func loadingSection(title: String) -> some View {
        Section {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
        }
    }

    private func errorSection(message: String, kind: Img2PromptModel.FailureKind) -> some View {
        Section {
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
                        .buttonBorderShape(.capsule)
                    case .visionNotSupported:
                        if model.availableProfiles.count > 1 {
                            Menu("切换模型") {
                                ForEach(model.availableProfiles) { profile in
                                    Toggle(
                                        isOn: Binding(
                                            get: { profile.id == model.activeProfile?.id },
                                            set: { _ in model.selectProfile(profile.id) }
                                        )
                                    ) {
                                        Text(profile.name)
                                    }
                                }
                            }
                            .menuOrder(.fixed)
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                        } else {
                            Button("前往配置 AI 模型") {
                                finish(with: .openLLMSettings)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                        }

                        Button("重试") {
                            model.retry()
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    case .general:
                        Button("重试") {
                            model.retry()
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
        }
    }

    private func readyTagsSection(candidates: [Img2PromptTagCandidate]) -> some View {
        Section {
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
            .padding(.vertical, 4)

            HStack(spacing: 14) {
                filterActionButton(
                    title: String(localized: "全选"),
                    isDisabled: model.isAllSelected
                ) {
                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                        model.selectAll()
                    }
                }

                if model.hasUnmatchedCandidates && model.hasCatalogMatchedCandidates {
                    filterActionButton(
                        title: String(localized: "仅标准词"),
                        isDisabled: model.isCatalogMatchedOnlySelected
                    ) {
                        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                            model.selectCatalogMatchedOnly()
                        }
                    }
                }

                Spacer()

                filterActionButton(
                    title: String(localized: "清空"),
                    isDisabled: model.selectedCandidates.isEmpty
                ) {
                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                        model.clearSelection()
                    }
                }
            }
        } header: {
            Text("识别标签（已选 \(model.selectedCandidates.count.formatted()) / \(candidates.count.formatted())）")
                .monospacedDigit()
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
            .contentShape(Rectangle().inset(by: -8))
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
