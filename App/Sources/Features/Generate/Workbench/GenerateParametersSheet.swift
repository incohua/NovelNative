import NovelCore
import SwiftUI
import UIKit

/// 生成参数半屏渐进披露面板：100% 采用 iOS 原生 `Form` 行，半屏首屏直达高频采样核心与种子张数，上拉展开采样细节与画布增强。
struct GenerateParametersSheet: View {
    private enum ResolutionOption: Hashable {
        case ratio(GenerateAspectRatio)
        case custom
    }

    @Bindable var model: GenerateModel
    var presentationMode: PanelPresentationMode = .sheet
    var initialDetent: PresentationDetent = .medium
    var scrollToCustomDimensions = false
    var focusSeedOnAppear = false
    @Binding var focusSeedTrigger: UUID?
    @Binding var scrollCustomTrigger: UUID?
    @Binding var resetTrigger: UUID?

    private enum FieldFocus: Hashable {
        case seed
        case customWidth
        case customHeight
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedField: FieldFocus?
    @State private var selectedDetent: PresentationDetent
    @State private var seedText = ""
    @State private var customWidthText = ""
    @State private var customHeightText = ""
    @State private var hasCopiedSeed = false
    @State private var seedClipboardFeedbackCount = 0
    @State private var isNewPresetEditorPresented = false
    @State private var isPresetManagerPresented = false
    @State private var scrollToCustomTask: Task<Void, Never>?
    @State private var focusSeedTask: Task<Void, Never>?

    init(
        model: GenerateModel,
        presentationMode: PanelPresentationMode = .sheet,
        initialDetent: PresentationDetent = .medium,
        scrollToCustomDimensions: Bool = false,
        focusSeedOnAppear: Bool = false,
        focusSeedTrigger: Binding<UUID?> = .constant(nil),
        scrollCustomTrigger: Binding<UUID?> = .constant(nil),
        resetTrigger: Binding<UUID?> = .constant(nil)
    ) {
        self.model = model
        self.presentationMode = presentationMode
        self.initialDetent = initialDetent
        self.scrollToCustomDimensions = scrollToCustomDimensions
        self.focusSeedOnAppear = focusSeedOnAppear
        _focusSeedTrigger = focusSeedTrigger
        _scrollCustomTrigger = scrollCustomTrigger
        _resetTrigger = resetTrigger
        _selectedDetent = State(initialValue: initialDetent)
    }

    private var panelAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var effortRowTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }

    private var isCustomResolution: Bool {
        if case .custom = model.params.resolution {
            return true
        }
        return false
    }

    private var supportsSizeTiers: Bool {
        !isCustomResolution && (model.activeAspectRatio?.supportsSizeTiers ?? false)
    }

    private var displayedSizeTier: GenerateSizeTier {
        model.activeSizeTier ?? .normal
    }

    private var currentDimensionsText: String {
        let dims = model.params.resolution.dimensions
        return "\(dims.width) × \(dims.height)"
    }

    private var seedModeBinding: Binding<SeedMode> {
        Binding(
            get: { model.seedMode },
            set: { selectSeedMode($0) }
        )
    }

    private var resolutionOptionBinding: Binding<ResolutionOption> {
        Binding(
            get: {
                if isCustomResolution {
                    return .custom
                }
                return .ratio(model.activeAspectRatio ?? .portrait)
            },
            set: { newOption in
                withAnimation(panelAnimation) {
                    switch newOption {
                    case .ratio(let ratio):
                        model.selectAspectRatio(ratio)
                    case .custom:
                        let dims = model.params.resolution.dimensions
                        model.params.resolution = .custom(width: dims.width, height: dims.height)
                    }
                }
            }
        )
    }

    private var sizeTierBinding: Binding<GenerateSizeTier> {
        Binding(
            get: { displayedSizeTier },
            set: { newTier in
                withAnimation(panelAnimation) {
                    model.selectSizeTier(newTier)
                }
            }
        )
    }

    private var showsSamplingDetailsSection: Bool {
        !model.params.model.isV5Medium
    }

    var body: some View {
        switch presentationMode {
        case .sheet:
            NavigationStack {
                parametersScrollContent
                    .navigationTitle("参数")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("重置", action: resetParameters)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成", action: closeSheet)
                                .buttonStyle(.borderedProminent)
                        }
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("完成", action: finishKeyboardEditing)
                        }
                    }
            }
            .presentationSizing(.form)
            .presentationDetents([.medium, .large], selection: $selectedDetent)
            .presentationDragIndicator(.visible)
        case .embedded:
            parametersScrollContent
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成", action: finishKeyboardEditing)
                    }
                }
        }
    }

    private var parametersScrollContent: some View {
        ScrollViewReader { scrollProxy in
            Form {
                parameterPresetsSection
                samplingCoreSection
                reproductionAndBatchSection
                if showsSamplingDetailsSection {
                    samplingDetailsSection
                        .transition(.opacity)
                }
                canvasAndDefaultsSection
            }
            .animation(panelAnimation, value: showsSamplingDetailsSection)
            .sensoryFeedback(.success, trigger: seedClipboardFeedbackCount)
            .navigationDestination(isPresented: $isPresetManagerPresented) {
                GenerationParameterPresetManagerView(model: model) {
                    isPresetManagerPresented = false
                    syncCustomDimensionTextFromModel()
                }
            }
            .sheet(isPresented: $isNewPresetEditorPresented) {
                GenerationParameterPresetEditorView(
                    preset: nil,
                    initialSnapshot: model.currentParameterSnapshot,
                    onSave: { id, name, parameters in
                        withAnimation(panelAnimation) {
                            _ = model.saveParameterPreset(
                                id: id,
                                name: name,
                                parameters: parameters,
                                applyImmediately: true
                            )
                        }
                        syncCustomDimensionTextFromModel()
                    }
                )
            }
            .onChange(of: resetTrigger) { _, trigger in
                guard trigger != nil else { return }
                resetTrigger = nil
                resetParameters()
            }
            .onAppear {
                let shouldReset = resetTrigger != nil
                let shouldFocusSeed = focusSeedOnAppear || focusSeedTrigger != nil
                let shouldScrollCustom = scrollToCustomDimensions || scrollCustomTrigger != nil

                if shouldReset {
                    resetTrigger = nil
                    resetParameters()
                }
                if shouldFocusSeed, model.seedMode == .random {
                    model.lockSeed()
                }
                syncSeedTextFromModel()
                syncCustomDimensionTextFromModel()
                if shouldScrollCustom {
                    scrollCustomTrigger = nil
                    scrollToCustomResolution(using: scrollProxy)
                } else if shouldFocusSeed {
                    focusSeedTrigger = nil
                    focusSeedFieldAfterDelay()
                }
            }
            .onChange(of: focusSeedTrigger) { _, trigger in
                guard trigger != nil else { return }
                focusSeedTrigger = nil
                if model.seedMode == .random {
                    model.lockSeed()
                }
                syncSeedTextFromModel()
                focusSeedFieldAfterDelay()
            }
            .onChange(of: scrollCustomTrigger) { _, trigger in
                guard trigger != nil else { return }
                scrollCustomTrigger = nil
                scrollToCustomResolution(using: scrollProxy)
            }
            .onChange(of: model.fixedSeed) { _, newSeed in
                hasCopiedSeed = false
                if let newSeed {
                    let formatted = String(newSeed)
                    if seedText != formatted {
                        seedText = formatted
                    }
                } else if !seedText.isEmpty {
                    seedText = ""
                }
            }
            .onChange(of: model.params.resolution) { _, _ in
                if focusedField != .customWidth && focusedField != .customHeight {
                    syncCustomDimensionTextFromModel()
                }
            }
            .onChange(of: focusedField) { oldField, newField in
                if newField != nil && presentationMode == .sheet && selectedDetent == .medium {
                    selectedDetent = .large
                }
                if oldField == .seed && newField != .seed {
                    finalizeSeedEditingIfEmpty()
                }
                if oldField == .customWidth && newField != .customWidth {
                    commitCustomWidthText()
                }
                if oldField == .customHeight && newField != .customHeight {
                    commitCustomHeightText()
                }
            }
            .onDisappear {
                scrollToCustomTask?.cancel()
                scrollToCustomTask = nil
                focusSeedTask?.cancel()
                focusSeedTask = nil
                focusedField = nil
                commitCustomWidthText()
                commitCustomHeightText()
                finalizeSeedEditingIfEmpty()
            }
        }
    }

    private func scrollToCustomResolution(using scrollProxy: ScrollViewProxy) {
        scrollToCustomTask?.cancel()
        scrollToCustomTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(panelAnimation) {
                scrollProxy.scrollTo("resolution-section", anchor: .top)
            }
            scrollToCustomTask = nil
        }
    }

    private func focusSeedFieldAfterDelay() {
        focusSeedTask?.cancel()
        focusSeedTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            focusedField = .seed
            focusSeedTask = nil
        }
    }

    private var parameterPresetsSection: some View {
        let matchedPreset = model.matchingParameterPreset
        let presets = model.parameterPresets

        return Section {
            HStack(spacing: 10) {
                Menu {
                    if !presets.isEmpty {
                        Section {
                            ForEach(presets) { preset in
                                Toggle(
                                    isOn: Binding(
                                        get: { matchedPreset?.id == preset.id },
                                        set: { _ in applyParameterPreset(preset) }
                                    )
                                ) {
                                    Text(preset.name)
                                    Text(preset.parameters.menuSubtitleText)
                                }
                            }
                        }
                    }

                    Section {
                        Button("新建预设…", systemImage: AppSymbols.add) {
                            presentNewPresetEditor()
                        }

                        if !presets.isEmpty {
                            Button("管理预设…", systemImage: AppSymbols.parameters) {
                                isPresetManagerPresented = true
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: AppSymbols.parameterPreset)
                            .foregroundStyle(matchedPreset != nil ? Color.accentColor : Color(.secondaryLabel))
                        Text(matchedPreset?.name ?? String(localized: "参数预设"))
                            .font(.body.weight(matchedPreset != nil ? .medium : .regular))
                            .foregroundStyle(matchedPreset != nil ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Image(systemName: AppSymbols.chevronUpDown)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .contentShape(.rect)
                }
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                .contentShape(.rect)
                .menuOrder(.fixed)
                .accessibilityIdentifier(AccessibilityID.Generate.parameterPresetsMenu)

                Button("新建参数预设", systemImage: AppSymbols.add) {
                    presentNewPresetEditor()
                }
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.14), in: .circle)
                .contentShape(Circle().inset(by: -6))
                .buttonStyle(.plain)
                .accessibilityIdentifier(AccessibilityID.Generate.saveParameterPresetButton)
            }
        }
    }

    private func presentNewPresetEditor() {
        focusedField = nil
        isNewPresetEditorPresented = true
    }

    private func applyParameterPreset(_ preset: GenerationParameterPreset) {
        focusedField = nil
        withAnimation(panelAnimation) {
            _ = model.applyParameterPreset(id: preset.id)
        }
        syncCustomDimensionTextFromModel()
    }

    private var samplingCoreSection: some View {
        Section {
            if model.selectedModel.supportsEffort {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text("推理强度")
                            .fixedSize()
                        Spacer(minLength: 8)
                        effortSegmentedPicker
                            .frame(width: 164)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("推理强度")
                        effortSegmentedPicker
                    }
                }
            }

            FormSliderRow(
                title: "引导系数",
                value: $model.params.scale,
                range: 1.0...10.0,
                step: 0.2,
                fractionLength: 1
            )

            if !model.params.model.isV5Medium {
                FormSliderRow(
                    title: "步数",
                    value: stepsBinding,
                    range: 1...50,
                    step: 1,
                    fractionLength: 0
                )
                .transition(effortRowTransition)
            }
        }
        .animation(panelAnimation, value: model.isMediumEffort)
    }

    private var reproductionAndBatchSection: some View {
        Section {
            seedModeRow

            if model.seedMode != .random {
                seedInputRow
                    .transition(effortRowTransition)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("生成张数")
                        .fixedSize()
                    Spacer(minLength: 8)
                    sampleCountSegmentedPicker
                        .frame(width: 176)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("生成张数")
                    sampleCountSegmentedPicker
                }
            }
        }
        .animation(panelAnimation, value: model.seedMode)
    }

    private var availableSamplers: [ImageSampler] {
        var list = ImageSampler.selectableSamplers
        if !list.contains(model.params.sampler) {
            list.append(model.params.sampler)
        }
        return list
    }

    private var samplingDetailsSection: some View {
        Section("采样细节") {
            if !model.params.model.isV5Medium {
                Picker("采样器", selection: $model.params.sampler) {
                    ForEach(availableSamplers, id: \.self) { sampler in
                        Text(NovelParameterLabels.samplerTitle(sampler)).tag(sampler)
                    }
                }
                .transition(effortRowTransition)

                FormSliderRow(
                    title: "引导重缩放",
                    value: $model.params.cfgRescale,
                    range: 0.0...1.0,
                    step: 0.05
                )
                .transition(effortRowTransition)
            }

            if !model.params.model.isV5Family {
                Picker("噪声调度", selection: $model.params.noiseSchedule) {
                    ForEach(NoiseSchedule.allCases, id: \.self) { schedule in
                        Text(NovelParameterLabels.scheduleTitle(schedule)).tag(schedule)
                    }
                }
                .transition(effortRowTransition)

                Toggle("Variety+", isOn: varietyPlusBinding)
                    .transition(.opacity)
                Toggle("Decrisper", isOn: $model.params.dynamicThresholding)
                    .transition(.opacity)
            }
        }
        .animation(panelAnimation, value: model.isMediumEffort)
        .animation(panelAnimation, value: model.params.model.isV5Family)
    }

    private var canvasAndDefaultsSection: some View {
        let dims = model.params.resolution.dimensions
        return Section("画布与默认增强") {
            Picker("画幅比例", selection: resolutionOptionBinding) {
                Text("2:3 竖幅").tag(ResolutionOption.ratio(.portrait))
                Text("1:1 方幅").tag(ResolutionOption.ratio(.square))
                Text("3:2 横幅").tag(ResolutionOption.ratio(.landscape))
                Text("9:16 壁纸").tag(ResolutionOption.ratio(.wallpaperPortrait))
                Text("16:9 壁纸").tag(ResolutionOption.ratio(.wallpaperLandscape))
                Text("自定义像素").tag(ResolutionOption.custom)
            }

            if supportsSizeTiers {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text("尺寸档位")
                            .fixedSize()
                        Spacer(minLength: 8)
                        sizeTierSegmentedPicker
                            .frame(width: 176)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("尺寸档位")
                        sizeTierSegmentedPicker
                    }
                }
            }

            if isCustomResolution {
                customDimensionRow(
                    title: "宽度",
                    text: $customWidthText,
                    value: dims.width,
                    field: .customWidth,
                    onStep: { newWidth in
                        focusedField = nil
                        withAnimation(panelAnimation) {
                            model.params.resolution = .custom(width: newWidth, height: dims.height)
                        }
                        syncCustomDimensionTextFromModel()
                    }
                )

                customDimensionRow(
                    title: "高度",
                    text: $customHeightText,
                    value: dims.height,
                    field: .customHeight,
                    onStep: { newHeight in
                        focusedField = nil
                        withAnimation(panelAnimation) {
                            model.params.resolution = .custom(width: dims.width, height: newHeight)
                        }
                        syncCustomDimensionTextFromModel()
                    }
                )

                if dims.width != dims.height {
                    Button {
                        swapDimensions()
                    } label: {
                        Label("交换宽高", systemImage: AppSymbols.swapDimensions)
                    }
                }
            } else {
                LabeledContent("像素尺寸") {
                    HStack(spacing: 10) {
                        Text(currentDimensionsText)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                            .animation(panelAnimation, value: currentDimensionsText)

                        if dims.width != dims.height {
                            Button("交换宽高", systemImage: AppSymbols.swapDimensions, action: swapDimensions)
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 40, height: 40)
                                .contentShape(.rect.inset(by: -2))
                        }
                    }
                }
            }

            if model.params.model.isV5Family {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text("自动质量词")
                            .fixedSize()
                        Spacer(minLength: 8)
                        qualityTagPresetSegmentedPicker
                            .frame(width: 176)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("自动质量词")
                        qualityTagPresetSegmentedPicker
                    }
                }

                Toggle("透明背景", isOn: $model.params.transparentBackground)
                Toggle("引号自动文字渲染", isOn: $model.params.autoTextRendering)
            } else {
                Toggle("自动质量词", isOn: $model.params.qualityToggle)
            }

            let isForcedHeavyUC = model.params.model.isV5Medium
            Picker(
                "负面词预设",
                selection: Binding(
                    get: { isForcedHeavyUC ? .heavy : model.params.ucPreset },
                    set: { model.params.ucPreset = $0 }
                )
            ) {
                ForEach(UndesiredContentPreset.allCases, id: \.self) { preset in
                    Text(NovelParameterLabels.ucPresetTitle(preset)).tag(preset)
                }
            }
            .disabled(isForcedHeavyUC)
        }
        .id("resolution-section")
        .animation(panelAnimation, value: isCustomResolution)
        .animation(panelAnimation, value: supportsSizeTiers)
    }

    private var effortSegmentedPicker: some View {
        Picker("推理强度", selection: $model.isMediumEffort) {
            Text("Medium").tag(true)
            Text("High").tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var sampleCountSegmentedPicker: some View {
        Picker("生成张数", selection: $model.params.sampleCount) {
            ForEach(1...4, id: \.self) { count in
                Text(count.formatted()).tag(count)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var sizeTierSegmentedPicker: some View {
        Picker("尺寸档位", selection: sizeTierBinding) {
            ForEach(GenerateSizeTier.allCases, id: \.self) { tier in
                Text(tier.title).tag(tier)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var qualityTagPresetSegmentedPicker: some View {
        Picker("自动质量词", selection: $model.params.qualityTagPreset) {
            Text("关闭").tag(QualityTagPreset.off)
            Text("标准").tag(QualityTagPreset.standard)
            Text("轻量").tag(QualityTagPreset.light)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func customDimensionRow(
        title: LocalizedStringKey,
        text: Binding<String>,
        value: Int,
        field: FieldFocus,
        onStep: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .fixedSize()
            Spacer(minLength: 4)
            TextField("px", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .focused($focusedField, equals: field)
                .frame(width: 56)
            Text("px")
                .foregroundStyle(.secondary)
                .fixedSize()
            Stepper(
                title,
                value: Binding(get: { value }, set: onStep),
                in: 512...2_048,
                step: 64
            )
            .labelsHidden()
            .fixedSize()
        }
    }

    private var seedModeRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text("种子")
                    .fixedSize()
                Spacer(minLength: 8)
                seedModeSegmentedPicker
                    .frame(width: 220)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("种子")
                seedModeSegmentedPicker
            }
        }
    }

    private var seedModeSegmentedPicker: some View {
        Picker("种子模式", selection: seedModeBinding) {
            Text("随机").tag(SeedMode.random)
            Text("固定").tag(SeedMode.locked)
            Text("+1").tag(SeedMode.increment)
            Text("−1").tag(SeedMode.decrement)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityIdentifier(AccessibilityID.Generate.seedModePicker)
    }

    private var seedInputRow: some View {
        HStack(spacing: 6) {
            TextField("输入种子", text: $seedText)
                .keyboardType(.numberPad)
                .monospacedDigit()
                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                .focused($focusedField, equals: .seed)
                .accessibilityIdentifier(AccessibilityID.Generate.seedTextField)
                .onChange(of: seedText) { _, newValue in
                    handleSeedTextEdited(newValue)
                }

            if !seedText.isEmpty {
                Button("清除种子", systemImage: AppSymbols.clearCircle, action: clearSeedText)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.body)
                    .foregroundStyle(Color(.tertiaryLabel))
                    .frame(width: 38, height: 40)
                    .contentShape(.rect.inset(by: -3))
            }

            Button("换一个种子", systemImage: AppSymbols.seedRandom, action: rollNewFixedSeed)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.body)
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 38, height: 40)
                .contentShape(.rect.inset(by: -3))
                .accessibilityIdentifier(AccessibilityID.Generate.seedRandomizeButton)

            if seedText.isEmpty {
                Button("粘贴种子", systemImage: AppSymbols.pasteboard, action: pasteSeedFromClipboard)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .font(.body)
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 38, height: 40)
                    .contentShape(.rect.inset(by: -3))
            } else {
                Button(
                    hasCopiedSeed ? "已复制" : "复制种子",
                    systemImage: hasCopiedSeed ? AppSymbols.copied : AppSymbols.copy,
                    action: copyCurrentSeed
                )
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .font(.body)
                .foregroundStyle(hasCopiedSeed ? Color.green : Color(.secondaryLabel))
                .frame(width: 38, height: 40)
                .contentShape(.rect.inset(by: -3))
                .accessibilityIdentifier(AccessibilityID.Generate.seedCopyButton)
            }
        }
    }

    private func selectSeedMode(_ candidate: SeedMode) {
        if candidate == .random && focusedField == .seed {
            focusedField = nil
        }
        withAnimation(panelAnimation) {
            model.setSeedMode(candidate)
        }
        syncSeedTextFromModel()
    }

    private var stepsBinding: Binding<Double> {
        Binding(
            get: { Double(model.params.steps) },
            set: { model.params.steps = Int($0.rounded()) }
        )
    }

    private var varietyPlusBinding: Binding<Bool> {
        Binding(
            get: { model.params.skipCfgAboveSigma != nil },
            set: { model.params.skipCfgAboveSigma = $0 ? 19.0 : nil }
        )
    }

    private func syncSeedTextFromModel() {
        seedText = model.fixedSeed.map { String($0) } ?? ""
    }

    private func handleSeedTextEdited(_ rawValue: String) {
        let digitsOnly = String(rawValue.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 })
        if digitsOnly.isEmpty {
            if !rawValue.isEmpty {
                seedText = ""
            }
            return
        }
        guard let parsed = ImageGenerationParams.parseSeed(digitsOnly) else { return }
        let normalized = String(parsed)
        if seedText != normalized {
            seedText = normalized
        }
        if model.fixedSeed != parsed {
            model.fixedSeed = parsed
        }
    }

    private func clearSeedText() {
        hasCopiedSeed = false
        seedText = ""
        focusedField = .seed
    }

    private func rollNewFixedSeed() {
        hasCopiedSeed = false
        withAnimation(panelAnimation) {
            model.randomizeFixedSeed()
        }
        syncSeedTextFromModel()
    }

    private func copyCurrentSeed() {
        guard let seed = model.fixedSeed else { return }
        UIPasteboard.general.string = String(seed)
        hasCopiedSeed = true
        seedClipboardFeedbackCount += 1
    }

    private func pasteSeedFromClipboard() {
        guard let raw = UIPasteboard.general.string else { return }
        let digitsOnly = String(raw.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 })
        guard let parsed = ImageGenerationParams.parseSeed(digitsOnly) else { return }
        hasCopiedSeed = false
        withAnimation(panelAnimation) {
            model.applyManualSeed(parsed)
        }
        syncSeedTextFromModel()
        seedClipboardFeedbackCount += 1
    }

    private func syncCustomDimensionTextFromModel() {
        let dims = model.params.resolution.dimensions
        customWidthText = String(dims.width)
        customHeightText = String(dims.height)
    }

    private func commitCustomWidthText() {
        guard isCustomResolution else { return }
        let dims = model.params.resolution.dimensions
        let digits = String(customWidthText.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 })
        if let raw = Int(digits) {
            let aligned = Self.alignedCustomDimension(raw)
            if aligned != dims.width {
                withAnimation(panelAnimation) {
                    model.params.resolution = .custom(width: aligned, height: dims.height)
                }
            }
        }
        syncCustomDimensionTextFromModel()
    }

    private func commitCustomHeightText() {
        guard isCustomResolution else { return }
        let dims = model.params.resolution.dimensions
        let digits = String(customHeightText.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 })
        if let raw = Int(digits) {
            let aligned = Self.alignedCustomDimension(raw)
            if aligned != dims.height {
                withAnimation(panelAnimation) {
                    model.params.resolution = .custom(width: dims.width, height: aligned)
                }
            }
        }
        syncCustomDimensionTextFromModel()
    }

    private static func alignedCustomDimension(_ value: Int) -> Int {
        let clamped = min(max(value, 512), 2_048)
        let snapped = ((clamped + 32) / 64) * 64
        return min(max(snapped, 512), 2_048)
    }

    private func swapDimensions() {
        focusedField = nil
        commitCustomWidthText()
        commitCustomHeightText()
        withAnimation(panelAnimation) {
            model.swapResolutionDimensions()
        }
        syncCustomDimensionTextFromModel()
    }

    private func finishKeyboardEditing() {
        let previous = focusedField
        focusedField = nil
        if previous == .customWidth {
            commitCustomWidthText()
        } else if previous == .customHeight {
            commitCustomHeightText()
        } else {
            finalizeSeedEditingIfEmpty()
        }
    }

    private func finalizeSeedEditingIfEmpty() {
        if model.isSeedLocked, seedText.isEmpty {
            withAnimation(panelAnimation) {
                model.setSeedModeRandom()
            }
        }
    }

    private func resetParameters() {
        focusedField = nil
        withAnimation(panelAnimation) {
            model.resetParameters()
        }
        seedText = ""
        hasCopiedSeed = false
        syncCustomDimensionTextFromModel()
    }

    private func closeSheet() {
        focusedField = nil
        commitCustomWidthText()
        commitCustomHeightText()
        finalizeSeedEditingIfEmpty()
        dismiss()
    }
}

#if DEBUG
    #Preview {
        GenerateParametersSheet(model: GenerateModel.preview())
    }
#endif
