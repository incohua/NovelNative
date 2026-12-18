import NovelCore
import SwiftUI

/// 参数预设独立新建/编辑页面：
/// 完整暴露并可独立配置模型、推理强度、平台默认注入质量词、平台默认负面词预设、采样参数与画布尺寸，
/// 采用与生成参数面板 100% 同构的原生 iOS 26 `Form` 分组规范。
struct GenerationParameterPresetEditorView: View {
    private enum ResolutionOption: Hashable {
        case ratio(GenerateAspectRatio)
        case custom
    }

    private enum FieldFocus: Hashable {
        case name
        case customWidth
        case customHeight
    }

    let editingPresetID: UUID?
    let currentWorkbenchSnapshot: GenerationParameterSnapshot?
    let onSave: (UUID?, String, GenerationParameterSnapshot) -> Void
    var onDelete: ((UUID) -> Void)?

    @State private var name: String
    @State private var snapshot: GenerationParameterSnapshot
    @State private var customWidthText = ""
    @State private var customHeightText = ""
    @FocusState private var focusedField: FieldFocus?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        preset: GenerationParameterPreset? = nil,
        initialSnapshot: GenerationParameterSnapshot,
        currentWorkbenchSnapshot: GenerationParameterSnapshot? = nil,
        onSave: @escaping (UUID?, String, GenerationParameterSnapshot) -> Void,
        onDelete: ((UUID) -> Void)? = nil
    ) {
        self.editingPresetID = preset?.id
        self.currentWorkbenchSnapshot = currentWorkbenchSnapshot
        self.onSave = onSave
        self.onDelete = onDelete
        _name = State(initialValue: preset?.name ?? "")
        _snapshot = State(initialValue: preset?.parameters ?? initialSnapshot)
    }

    private var isEditingExisting: Bool {
        editingPresetID != nil
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var panelAnimation: Animation {
        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.24)
    }

    private var modelPickerBinding: Binding<NovelImageModel> {
        Binding(
            get: { snapshot.model.pickerRepresentative },
            set: { candidate in
                withAnimation(panelAnimation) {
                    var target = candidate
                    if candidate.supportsEffort, snapshot.model.isV5Medium {
                        target = candidate.withEffort(medium: true)
                    }
                    snapshot.model = target
                    if !snapshot.datasetMode.isSupported(by: target) {
                        snapshot.datasetMode = .standard
                    }
                }
            }
        )
    }

    private var effortBinding: Binding<Bool> {
        Binding(
            get: { snapshot.model.isV5Medium },
            set: { isMedium in
                withAnimation(panelAnimation) {
                    snapshot.model = snapshot.model.withEffort(medium: isMedium)
                }
            }
        )
    }

    private var qualityToggleBinding: Binding<Bool> {
        Binding(
            get: { snapshot.qualityTagPreset.isEnabled },
            set: { enabled in
                snapshot.qualityTagPreset = enabled ? .standard : .off
            }
        )
    }

    private var stepsBinding: Binding<Double> {
        Binding(
            get: { Double(snapshot.steps) },
            set: { snapshot.steps = Int($0.rounded()) }
        )
    }

    private var varietyPlusBinding: Binding<Bool> {
        Binding(
            get: { snapshot.skipCfgAboveSigma != nil },
            set: { enabled in
                snapshot.skipCfgAboveSigma = enabled ? 58.0 : nil
            }
        )
    }

    private var isCustomResolution: Bool {
        if case .custom = snapshot.resolution {
            return true
        }
        return false
    }

    private var activeAspectRatio: GenerateAspectRatio? {
        GenerateAspectRatio.from(snapshot.resolution)
    }

    private var activeSizeTier: GenerateSizeTier? {
        GenerateSizeTier.from(snapshot.resolution)
    }

    private var supportsSizeTiers: Bool {
        !isCustomResolution && (activeAspectRatio?.supportsSizeTiers ?? false)
    }

    private var resolutionOptionBinding: Binding<ResolutionOption> {
        Binding(
            get: {
                if isCustomResolution {
                    return .custom
                }
                return .ratio(activeAspectRatio ?? .portrait)
            },
            set: { newOption in
                withAnimation(panelAnimation) {
                    switch newOption {
                    case .ratio(let ratio):
                        if ratio.supportsSizeTiers {
                            let tier = activeSizeTier ?? .normal
                            snapshot.resolution = tier.preset(for: ratio)
                        } else {
                            snapshot.resolution = GenerateSizeTier.normal.preset(for: ratio)
                        }
                    case .custom:
                        let dims = snapshot.resolution.dimensions
                        snapshot.resolution = .custom(width: dims.width, height: dims.height)
                    }
                }
                syncCustomDimensionText()
            }
        )
    }

    private var sizeTierBinding: Binding<GenerateSizeTier> {
        Binding(
            get: { activeSizeTier ?? .normal },
            set: { newTier in
                let ratio = activeAspectRatio ?? .portrait
                withAnimation(panelAnimation) {
                    snapshot.resolution = newTier.preset(for: ratio)
                }
                syncCustomDimensionText()
            }
        )
    }

    private var availableDatasetModes: [PromptDatasetMode] {
        PromptDatasetMode.allCases.filter { $0.isSupported(by: snapshot.model) }
    }

    private var availableSamplers: [ImageSampler] {
        var list = ImageSampler.selectableSamplers
        if !list.contains(snapshot.sampler) {
            list.append(snapshot.sampler)
        }
        return list
    }

    private var currentDimensionsText: String {
        let dims = snapshot.resolution.dimensions
        return "\(dims.width) × \(dims.height)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("名称") {
                    TextField("预设名称", text: $name)
                        .focused($focusedField, equals: .name)
                        .accessibilityIdentifier(AccessibilityID.Generate.parameterPresetNameField)
                }

                modelSection
                platformDefaultsSection
                samplingCoreSection

                if !snapshot.model.isV5Medium {
                    samplingDetailsSection
                        .transition(.opacity)
                }

                canvasSection

                if isEditingExisting {
                    managementSection
                }
            }
            .animation(panelAnimation, value: snapshot.model)
            .animation(panelAnimation, value: isCustomResolution)
            .animation(panelAnimation, value: supportsSizeTiers)
            .navigationTitle(isEditingExisting ? "编辑参数预设" : "新建参数预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: closeWithoutSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: saveAndDismiss)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSave)
                        .accessibilityIdentifier(AccessibilityID.Generate.parameterPresetSaveButton)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        focusedField = nil
                    }
                }
            }
            .onAppear {
                syncCustomDimensionText()
            }
            .onChange(of: focusedField) { oldField, newField in
                if oldField == .customWidth && newField != .customWidth {
                    commitCustomWidthText()
                }
                if oldField == .customHeight && newField != .customHeight {
                    commitCustomHeightText()
                }
            }
            .onDisappear {
                commitCustomWidthText()
                commitCustomHeightText()
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.large])
    }

    private var modelSection: some View {
        Section("模型与模式") {
            Picker("模型", selection: modelPickerBinding) {
                ForEach(NovelParameterLabels.primaryModels, id: \.rawIdentifier) { candidate in
                    Text(NovelParameterLabels.modelTitle(candidate)).tag(candidate)
                }
            }

            if availableDatasetModes.count > 1 {
                Picker("模式", selection: $snapshot.datasetMode) {
                    ForEach(availableDatasetModes, id: \.self) { mode in
                        Text(NovelParameterLabels.datasetModeTitle(mode)).tag(mode)
                    }
                }
            }

            if snapshot.model.supportsEffort {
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
        }
    }

    private var platformDefaultsSection: some View {
        Section("平台默认增强") {
            if snapshot.model.isV5Family {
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
            } else {
                Toggle("自动质量词", isOn: qualityToggleBinding)
            }

            let isForcedHeavyUC = snapshot.model.isV5Medium
            Picker(
                "负面词预设",
                selection: Binding(
                    get: { isForcedHeavyUC ? .heavy : snapshot.ucPreset },
                    set: { snapshot.ucPreset = $0 }
                )
            ) {
                ForEach(UndesiredContentPreset.allCases, id: \.self) { preset in
                    Text(NovelParameterLabels.ucPresetTitle(preset)).tag(preset)
                }
            }
            .disabled(isForcedHeavyUC)

            if snapshot.model.isV5Family {
                Toggle("透明背景", isOn: $snapshot.transparentBackground)
                Toggle("引号自动文字渲染", isOn: $snapshot.autoTextRendering)
            }
        }
    }

    private var samplingCoreSection: some View {
        Section("采样与批次") {
            FormSliderRow(
                title: "引导系数",
                value: $snapshot.scale,
                range: 1.0...10.0,
                step: 0.2,
                fractionLength: 1
            )

            if !snapshot.model.isV5Medium {
                FormSliderRow(
                    title: "步数",
                    value: stepsBinding,
                    range: 1...50,
                    step: 1,
                    fractionLength: 0
                )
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
    }

    private var samplingDetailsSection: some View {
        Section("采样细节") {
            Picker("采样器", selection: $snapshot.sampler) {
                ForEach(availableSamplers, id: \.self) { sampler in
                    Text(NovelParameterLabels.samplerTitle(sampler)).tag(sampler)
                }
            }

            FormSliderRow(
                title: "引导重缩放",
                value: $snapshot.cfgRescale,
                range: 0.0...1.0,
                step: 0.05
            )

            if !snapshot.model.isV5Family {
                Picker("噪声调度", selection: $snapshot.noiseSchedule) {
                    ForEach(NoiseSchedule.allCases, id: \.self) { schedule in
                        Text(NovelParameterLabels.scheduleTitle(schedule)).tag(schedule)
                    }
                }

                Toggle("Variety+", isOn: varietyPlusBinding)
                Toggle("Decrisper", isOn: $snapshot.dynamicThresholding)
            }
        }
    }

    private var canvasSection: some View {
        let dims = snapshot.resolution.dimensions
        return Section("画布尺寸") {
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
                        snapshot.resolution = .custom(width: newWidth, height: dims.height)
                        syncCustomDimensionText()
                    }
                )

                customDimensionRow(
                    title: "高度",
                    text: $customHeightText,
                    value: dims.height,
                    field: .customHeight,
                    onStep: { newHeight in
                        focusedField = nil
                        snapshot.resolution = .custom(width: dims.width, height: newHeight)
                        syncCustomDimensionText()
                    }
                )

                if dims.width != dims.height {
                    Button(action: swapDimensions) {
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
        }
    }

    @ViewBuilder
    private var managementSection: some View {
        Section {
            if let currentWorkbenchSnapshot, currentWorkbenchSnapshot != snapshot {
                Button {
                    withAnimation(panelAnimation) {
                        snapshot = currentWorkbenchSnapshot
                    }
                    syncCustomDimensionText()
                } label: {
                    Label("填入当前工作台参数", systemImage: AppSymbols.refresh)
                }
            }

            if let editingPresetID, let onDelete {
                Button("删除预设", role: .destructive) {
                    focusedField = nil
                    onDelete(editingPresetID)
                    dismiss()
                }
            }
        }
    }

    private var effortSegmentedPicker: some View {
        Picker("推理强度", selection: effortBinding) {
            Text("Medium").tag(true)
            Text("High").tag(false)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var qualityTagPresetSegmentedPicker: some View {
        Picker("自动质量词", selection: $snapshot.qualityTagPreset) {
            Text("关闭").tag(QualityTagPreset.off)
            Text("标准").tag(QualityTagPreset.standard)
            Text("轻量").tag(QualityTagPreset.light)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var sampleCountSegmentedPicker: some View {
        Picker("生成张数", selection: $snapshot.sampleCount) {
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

    private func swapDimensions() {
        focusedField = nil
        withAnimation(panelAnimation) {
            switch snapshot.resolution {
            case .smallPortrait:
                snapshot.resolution = .smallLandscape
            case .smallLandscape:
                snapshot.resolution = .smallPortrait
            case .normalPortrait:
                snapshot.resolution = .normalLandscape
            case .normalLandscape:
                snapshot.resolution = .normalPortrait
            case .largePortrait:
                snapshot.resolution = .largeLandscape
            case .largeLandscape:
                snapshot.resolution = .largePortrait
            case .wallpaperPortrait:
                snapshot.resolution = .wallpaperLandscape
            case .wallpaperLandscape:
                snapshot.resolution = .wallpaperPortrait
            case .custom(let width, let height):
                snapshot.resolution = .custom(width: height, height: width)
            case .smallSquare, .normalSquare, .largeSquare:
                break
            }
        }
        syncCustomDimensionText()
    }

    private func syncCustomDimensionText() {
        let dims = snapshot.resolution.dimensions
        customWidthText = String(dims.width)
        customHeightText = String(dims.height)
    }

    private func commitCustomWidthText() {
        guard isCustomResolution else { return }
        let dims = snapshot.resolution.dimensions
        if let parsed = Int(customWidthText.trimmingCharacters(in: .whitespacesAndNewlines)), parsed > 0 {
            let aligned = Self.alignCustomDimension(parsed)
            snapshot.resolution = .custom(width: aligned, height: dims.height)
        }
        syncCustomDimensionText()
    }

    private func commitCustomHeightText() {
        guard isCustomResolution else { return }
        let dims = snapshot.resolution.dimensions
        if let parsed = Int(customHeightText.trimmingCharacters(in: .whitespacesAndNewlines)), parsed > 0 {
            let aligned = Self.alignCustomDimension(parsed)
            snapshot.resolution = .custom(width: dims.width, height: aligned)
        }
        syncCustomDimensionText()
    }

    private static func alignCustomDimension(_ value: Int) -> Int {
        let clamped = min(max(value, 512), 2_048)
        return ((clamped + 32) / 64) * 64
    }

    private func closeWithoutSaving() {
        focusedField = nil
        dismiss()
    }

    private func saveAndDismiss() {
        focusedField = nil
        commitCustomWidthText()
        commitCustomHeightText()
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let normalized = GenerationParameterSnapshot(
            model: snapshot.model,
            datasetMode: snapshot.datasetMode,
            scale: snapshot.scale,
            steps: snapshot.steps,
            sampleCount: snapshot.sampleCount,
            sampler: snapshot.sampler,
            cfgRescale: snapshot.cfgRescale,
            noiseSchedule: snapshot.noiseSchedule,
            skipCfgAboveSigma: snapshot.skipCfgAboveSigma,
            dynamicThresholding: snapshot.dynamicThresholding,
            resolution: snapshot.resolution,
            qualityTagPreset: snapshot.qualityTagPreset.resolved(for: snapshot.model),
            transparentBackground: snapshot.model.isV5Family ? snapshot.transparentBackground : false,
            autoTextRendering: snapshot.model.isV5Family ? snapshot.autoTextRendering : true,
            ucPreset: snapshot.model.isV5Medium ? .heavy : snapshot.ucPreset
        )
        onSave(editingPresetID, trimmedName, normalized)
        dismiss()
    }
}

#if DEBUG
    #Preview {
        GenerationParameterPresetEditorView(
            initialSnapshot: GenerationParameterSnapshot(
                model: .v5Full,
                qualityTagPreset: .off,
                ucPreset: .none
            ),
            onSave: { _, _, _ in }
        )
    }
#endif
