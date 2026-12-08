import NovelCore
import SwiftUI

/// 生成页唯一一级主控栏（`+ 素材` · `画幅` · `配方` · `参数` · 右端 `生成 / 停止环`）：
/// Compact 嵌于底部 `GenerateComposerCardView`，Regular 嵌于右侧常驻编辑栏底部，确保改一处双端自动同步。
struct GenerateControlBarView: View {
    @Bindable var model: GenerateModel
    var showsPanelShortcuts = true
    var onTriggerMetadataImport: (MetadataImportSource) -> Void = { _ in }
    var onTriggerImg2Prompt: ((MetadataImportSource) -> Void)? = nil
    var onOpenStylePresets: (() -> Void)? = nil
    var onOpenParameters: (() -> Void)? = nil
    var onOpenCustomResolution: (() -> Void)? = nil
    var onBeforeGenerate: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let controlHeight: CGFloat = 40

    private var summaryAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    private var isCustomResolution: Bool {
        if case .custom = model.selectedResolution {
            return true
        }
        return false
    }

    private var primaryRatioBinding: Binding<GenerateAspectRatio?> {
        Binding(
            get: {
                guard !isCustomResolution,
                    let ratio = model.activeAspectRatio,
                    ratio.supportsSizeTiers
                else {
                    return nil
                }
                return ratio
            },
            set: { newRatio in
                guard let newRatio else { return }
                withAnimation(summaryAnimation) {
                    model.selectAspectRatio(newRatio)
                }
            }
        )
    }

    var body: some View {
        HStack(spacing: 6) {
            plusMenuButton
            formatMenuButton
            if showsPanelShortcuts {
                recipeButton
                parametersButton
            }
            Spacer(minLength: 4)
            if model.settings.hasSubscriptionMetrics {
                estimatedCostPill
            }
            GenerateTrailingActionLeaf(
                model: model,
                controlHeight: Self.controlHeight,
                reduceMotion: reduceMotion,
                onTriggerGenerate: triggerGenerate,
                onTriggerStop: triggerStopGeneration
            )
        }
    }

    private var plusMenuButton: some View {
        Menu {
            Section {
                Button("从相册选图…", systemImage: AppSymbols.photo) {
                    onTriggerMetadataImport(.photoLibrary)
                }

                Button("从文件导入…", systemImage: AppSymbols.folder) {
                    onTriggerMetadataImport(.files)
                }

                if let onTriggerImg2Prompt {
                    Menu("看图反推", systemImage: AppSymbols.img2Prompt) {
                        Button("从相册选图…", systemImage: AppSymbols.photo) {
                            onTriggerImg2Prompt(.photoLibrary)
                        }
                        Button("从文件选图…", systemImage: AppSymbols.folder) {
                            onTriggerImg2Prompt(.files)
                        }
                    }
                }
            }

            if model.supportsReferenceImagesForActiveServer || model.settings.activeProfile.apiStyle != .openAIImages {
                Section {
                    if model.supportsReferenceImagesForActiveServer {
                        Button(action: openReferenceSettings) {
                            Text("参考图设置…")
                            if let referenceSubtitle = plusMenuReferenceSubtitle {
                                Text(referenceSubtitle)
                            }
                            Image(systemName: AppSymbols.gallery)
                        }
                        .accessibilityIdentifier(AccessibilityID.Generate.openReferencesMenuItem)
                    }

                    if model.supportsImg2ImgForActiveServer {
                        Button("涂鸦画布…", systemImage: AppSymbols.sketchCanvas) {
                            model.openSketchCanvas(sourceImageData: nil, initialMode: .sketch)
                        }
                        .accessibilityIdentifier(AccessibilityID.Generate.openSketchCanvasMenuItem)
                    }

                    if model.settings.activeProfile.apiStyle != .openAIImages {
                        Button(action: openMultiCharacter) {
                            Text("多角色…")
                            if model.activeCharacterCount > 0 {
                                Text("\(model.activeCharacterCount.formatted()) 位")
                            }
                            Image(systemName: AppSymbols.characters)
                        }
                        .accessibilityIdentifier(AccessibilityID.Generate.openMultiCharacterMenuItem)
                    }
                }
            }
        } label: {
            Image(systemName: AppSymbols.add)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(width: Self.controlHeight, height: Self.controlHeight)
                .background(Color(.tertiarySystemFill), in: .circle)
                .contentShape(Circle().inset(by: -2))
        }
        .menuOrder(.fixed)
        .accessibilityLabel("添加图片或参考设置")
        .accessibilityIdentifier(AccessibilityID.Generate.attachmentsMenu)
    }

    private var plusMenuReferenceSubtitle: String? {
        if model.hasActiveReferenceImages && model.hasActiveImg2Img {
            return "\(model.activeReferenceCount.formatted()) \(String(localized: "张")) · \(String(localized: "图生图"))"
        }
        if model.hasActiveImg2Img {
            return String(localized: "图生图")
        }
        if model.hasActiveReferenceImages {
            return "\(model.activeReferenceCount.formatted()) \(String(localized: "张"))"
        }
        return nil
    }

    private var formatMenuButton: some View {
        let currentRatio = model.activeAspectRatio ?? .portrait
        let sizeDisplayRatio: GenerateAspectRatio = currentRatio.supportsSizeTiers ? currentRatio : .portrait
        let isHighlighted = isCustomResolution || (model.activeSizeTier != nil && model.activeSizeTier != .normal)
        let pillLabel = NovelParameterLabels.resolutionPillLabel(model.selectedResolution)
        let shortLabel = NovelParameterLabels.resolutionShortRatio(model.selectedResolution)
        let ratioSymbol = isCustomResolution ? AppSymbols.aspectRatio : currentRatio.systemImage

        return Menu {
            Picker("常用比例", selection: primaryRatioBinding) {
                ForEach(GenerateAspectRatio.primaryCases, id: \.self) { ratio in
                    Label(ratio.shortLabel, systemImage: ratio.systemImage)
                        .tag(Optional(ratio))
                }
            }
            .pickerStyle(.palette)
            .menuActionDismissBehavior(.disabled)

            Section {
                ForEach(GenerateSizeTier.allCases, id: \.self) { tier in
                    Toggle(
                        isOn: Binding(
                            get: { !isCustomResolution && model.activeSizeTier == tier },
                            set: { _ in
                                withAnimation(summaryAnimation) {
                                    model.selectSizeTier(tier)
                                }
                            }
                        )
                    ) {
                        Text(tier.title)
                        Text(tier.dimensionsText(for: sizeDisplayRatio))
                        Image(systemName: tier.systemImage)
                    }
                    .menuActionDismissBehavior(.disabled)
                }
            }

            Section {
                Menu("更多尺寸…", systemImage: AppSymbols.aspectRatio) {
                    ForEach(GenerateAspectRatio.wallpaperCases, id: \.self) { ratio in
                        let dims = GenerateSizeTier.normal.dimensionsText(for: ratio)
                        Toggle(
                            isOn: Binding(
                                get: { !isCustomResolution && model.activeAspectRatio == ratio },
                                set: { _ in
                                    withAnimation(summaryAnimation) {
                                        model.selectAspectRatio(ratio)
                                    }
                                }
                            )
                        ) {
                            Text(ratioMenuTitle(for: ratio))
                            Text(dims)
                            Image(systemName: ratio.systemImage)
                        }
                    }

                    Divider()

                    Button(
                        "自定义尺寸…",
                        systemImage: AppSymbols.parameters,
                        action: openCustomResolutionParameters
                    )
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ratioSymbol)
                    .font(.subheadline)
                    .foregroundStyle(isHighlighted ? Color.accentColor : Color(.secondaryLabel))
                    .frame(width: 17, height: 17)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                    .animation(summaryAnimation, value: ratioSymbol)

                ViewThatFits(in: .horizontal) {
                    Text(pillLabel)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Text(shortLabel)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    Text(shortLabel)
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                .foregroundStyle(isHighlighted ? Color.accentColor : Color.primary)
                .animation(summaryAnimation, value: model.selectedResolution)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.controlHeight)
            .background(
                isHighlighted ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                in: .capsule
            )
            .contentShape(.capsule)
            .animation(summaryAnimation, value: isHighlighted)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("画幅，\(NovelParameterLabels.resolutionTitle(model.selectedResolution))")
        .accessibilityIdentifier(AccessibilityID.Generate.aspectRatioMenu)
    }

    private var recipeButton: some View {
        let activePreset = model.activeStylePreset
        let isActive = activePreset != nil

        return Button(action: openStylePresets) {
            Image(systemName: AppSymbols.stylePreset)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isActive ? Color.accentColor : Color(.secondaryLabel))
                .frame(width: Self.controlHeight, height: Self.controlHeight)
                .background(
                    isActive ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                    in: .circle
                )
                .contentShape(Circle().inset(by: -2))
                .animation(summaryAnimation, value: isActive)
        }
        .buttonStyle(GenerateControlActionButtonStyle(reduceMotion: reduceMotion))
        .contextMenu {
            if let activePreset {
                Button("切换配方…", systemImage: AppSymbols.stylePreset, action: openStylePresets)
                Button(
                    "取消套用「\(activePreset.name)」",
                    systemImage: AppSymbols.close,
                    role: .destructive
                ) {
                    withAnimation(summaryAnimation) {
                        model.clearStylePreset()
                    }
                }
            }
        }
        .accessibilityLabel(
            activePreset.map { String(localized: "配方，已启用 \($0.name)") }
                ?? String(localized: "配方")
        )
        .accessibilityIdentifier(AccessibilityID.Generate.stylePresetsButton)
    }

    private var parametersButton: some View {
        let isActive = model.hasCustomSamplingParameters

        return Button(action: openParameters) {
            Image(systemName: AppSymbols.parameters)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isActive ? Color.accentColor : Color(.secondaryLabel))
                .frame(width: Self.controlHeight, height: Self.controlHeight)
                .background(
                    isActive ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                    in: .circle
                )
                .contentShape(Circle().inset(by: -2))
                .animation(summaryAnimation, value: isActive)
        }
        .buttonStyle(GenerateControlActionButtonStyle(reduceMotion: reduceMotion))
        .accessibilityLabel("参数")
        .accessibilityIdentifier(AccessibilityID.Generate.parametersButton)
    }

    private var estimatedCostPill: some View {
        let cost = model.estimatedAnlas
        let isInsufficient =
            cost > 0
            && (model.settings.subscription?.totalAnlas).map { cost > $0 } ?? false

        return HStack(spacing: 3) {
            if cost > 0 {
                Image(systemName: AppSymbols.serverOfficial)
                    .font(.caption2.weight(.semibold))
                Text(cost.formatted())
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
            } else {
                Text("免费")
                    .font(.footnote.weight(.semibold))
            }
        }
        .foregroundStyle(estimatedCostForeground(cost: cost, isInsufficient: isInsufficient))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(
            estimatedCostBackground(cost: cost, isInsufficient: isInsufficient),
            in: .capsule
        )
        .animation(summaryAnimation, value: cost)
        .animation(summaryAnimation, value: isInsufficient)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(estimatedCostAccessibilityLabel(cost: cost, isInsufficient: isInsufficient))
    }

    private func estimatedCostForeground(cost: Int, isInsufficient: Bool) -> Color {
        if cost > 0 && isInsufficient {
            return .orange
        }
        return Color(.secondaryLabel)
    }

    private func estimatedCostBackground(cost: Int, isInsufficient: Bool) -> Color {
        if cost > 0 && isInsufficient {
            return Color.orange.opacity(0.14)
        }
        return Color(.tertiarySystemFill)
    }

    private func estimatedCostAccessibilityLabel(cost: Int, isInsufficient: Bool) -> String {
        if cost == 0 {
            return String(localized: "本次生成预计免费")
        }
        if isInsufficient {
            return String(localized: "预计消耗 \(cost.formatted()) 点，当前余额不足")
        }
        return String(localized: "预计消耗 \(cost.formatted()) 点")
    }

    private func ratioMenuTitle(for ratio: GenerateAspectRatio) -> String {
        switch ratio {
        case .portrait:
            return String(localized: "2:3 竖幅")
        case .square:
            return String(localized: "1:1 方幅")
        case .landscape:
            return String(localized: "3:2 横幅")
        case .wallpaperPortrait:
            return String(localized: "9:16 壁纸")
        case .wallpaperLandscape:
            return String(localized: "16:9 壁纸")
        }
    }

    private func triggerGenerate() {
        onBeforeGenerate?()
        model.startGeneration()
    }

    private func triggerStopGeneration() {
        model.stopGeneration()
    }

    private func openStylePresets() {
        if let onOpenStylePresets {
            onOpenStylePresets()
        } else {
            model.activeSheet = .stylePresets
        }
    }

    private func openReferenceSettings() {
        model.openReferences(initialMode: model.referenceDraft.mode)
    }

    private func openMultiCharacter() {
        model.activeSheet = .multiCharacter
    }

    private func openParameters() {
        if let onOpenParameters {
            onOpenParameters()
        } else {
            model.activeSheet = .parameters
        }
    }

    private func openCustomResolutionParameters() {
        if let onOpenCustomResolution {
            onOpenCustomResolution()
        } else {
            model.openCustomResolutionParameters()
        }
    }
}

/// 隔离订阅 `model.phase`（SSE 步数进度）的叶子视图，避免流式中间帧高频重算整条 `GenerateControlBarView`。
private struct GenerateTrailingActionLeaf: View {
    let model: GenerateModel
    let controlHeight: CGFloat
    let reduceMotion: Bool
    let onTriggerGenerate: () -> Void
    let onTriggerStop: () -> Void

    private var summaryAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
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

    private var generationProgress: Double? {
        guard case .generating(let batch) = model.phase else { return nil }
        let expectedSteps = model.selectedModel.isV5Medium ? 14 : max(1, model.steps)
        return batch.estimatedProgress(totalSteps: expectedSteps)
    }

    var body: some View {
        let isGenerating = model.isGenerating
        let canSend = model.canStartGeneration

        ZStack {
            Button(action: onTriggerGenerate) {
                Image(systemName: AppSymbols.submit)
                    .font(.body.weight(.bold))
                    .foregroundStyle(canSend ? .white : Color(.tertiaryLabel))
                    .frame(width: controlHeight, height: controlHeight)
                    .background(
                        canSend ? Color.accentColor : Color(.tertiarySystemFill),
                        in: .circle
                    )
                    .contentShape(Circle().inset(by: -2))
            }
            .buttonStyle(GenerateControlActionButtonStyle(reduceMotion: reduceMotion))
            .disabled(!canSend || isGenerating)
            .opacity(isGenerating ? 0 : 1)
            .scaleEffect(reduceMotion ? 1.0 : (isGenerating ? 0.84 : 1.0))
            .animation(sendButtonAnimation(isGenerating: isGenerating), value: isGenerating)
            .animation(summaryAnimation, value: canSend)
            .allowsHitTesting(!isGenerating)
            .accessibilityHidden(isGenerating)
            .accessibilityLabel("生成")
            .accessibilityIdentifier(AccessibilityID.Generate.submitButton)

            if isGenerating {
                GenerateStopRingButton(
                    progress: generationProgress,
                    size: controlHeight,
                    action: onTriggerStop
                )
                .accessibilityIdentifier(AccessibilityID.Generate.stopButton)
                .transition(stopRingTransition)
            }
        }
        .frame(width: controlHeight, height: controlHeight)
        .contentShape(Circle().inset(by: -2))
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24), value: isGenerating)
    }
}

struct GenerateControlActionButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.92 : 1.0))
            .opacity(configuration.isPressed ? 0.82 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.16),
                value: configuration.isPressed
            )
    }
}

#if DEBUG
    #Preview {
        let model = GenerateModel.preview()
        return GenerateControlBarView(model: model)
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground))
    }
#endif
