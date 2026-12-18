import NovelCore
import SwiftUI

/// Enhance / V5 Max✨ Enhance 一键增强细化面板：半屏起弹，采用原生 `Form` 分组与系统语义控件。
struct EnhanceSheet: View {
    @Bindable var model: GenerateModel

    @State private var promptDraft: String
    @State private var magnitude: EnhanceMagnitude = .level3
    @State private var useCustomStrengthNoise = false
    @State private var customStrength = EnhanceMagnitude.level3.strength
    @State private var customNoise = EnhanceMagnitude.level3.noise
    @State private var colorCorrect = true
    @State private var scaleOption: EnhanceScaleOption
    @State private var selectedBlurSigma: Double = 0.0
    @State private var selectedDetent: PresentationDetent = .medium
    @FocusState private var isPromptFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private var sourceDimensions: (width: Int, height: Int) {
        model.selectedImageDimensions
    }

    private var alignedSourceDimensions: (width: Int, height: Int) {
        ResolutionPreset.matching(width: sourceDimensions.width, height: sourceDimensions.height).dimensions
    }

    private var supportsMaxEnhance: Bool {
        MaxEnhanceGeometry.canApplyMaxEnhance(
            model: model.selectedModel,
            inputWidth: alignedSourceDimensions.width,
            inputHeight: alignedSourceDimensions.height,
            isInfill: false
        )
    }

    private var availableScaleOptions: [EnhanceScaleOption] {
        supportsMaxEnhance ? [.original, .scale15x, .v5MaxEnhance] : [.original, .scale15x]
    }

    private var effectiveStrength: Double {
        useCustomStrengthNoise ? customStrength : magnitude.strength
    }

    private var effectiveNoise: Double {
        useCustomStrengthNoise ? customNoise : magnitude.noise
    }

    private var previewOutputDimensions: (width: Int, height: Int) {
        switch scaleOption {
        case .original:
            return alignedSourceDimensions
        case .scale15x:
            let scaled = MaxEnhanceGeometry.scaled15xResolution(
                inputWidth: sourceDimensions.width,
                inputHeight: sourceDimensions.height
            )
            return (scaled.width, scaled.height)
        case .v5MaxEnhance:
            if let geo = MaxEnhanceGeometry.resolve(
                inputWidth: alignedSourceDimensions.width,
                inputHeight: alignedSourceDimensions.height
            ) {
                return (geo.outputSize.width, geo.outputSize.height)
            }
            return alignedSourceDimensions
        }
    }

    private var estimatedAnlas: Int {
        var previewParams = model.params
        previewParams.directorReferences = []
        previewParams.vibeReferences = []
        previewParams.normalizeVibeStrength = false
        previewParams.sampleCount = 1
        let isMax = scaleOption == .v5MaxEnhance && supportsMaxEnhance
        if scaleOption == .scale15x {
            let scaled = MaxEnhanceGeometry.scaled15xResolution(
                inputWidth: sourceDimensions.width,
                inputHeight: sourceDimensions.height
            )
            previewParams.resolution = .custom(width: scaled.width, height: scaled.height)
        } else {
            previewParams.resolution = ResolutionPreset.matching(
                width: sourceDimensions.width,
                height: sourceDimensions.height
            )
        }
        previewParams.img2img = Img2ImgParameters(
            sourceImageData: Data([0x01]),
            strength: effectiveStrength,
            noise: effectiveNoise,
            colorCorrect: colorCorrect,
            upscaledEnhance: isMax,
            upscaleBlurSigma: isMax && selectedBlurSigma > 0 ? selectedBlurSigma : nil
        )
        return AnlasCalculator.estimateSequentialCost(
            for: previewParams,
            isOpus: model.settings.subscription?.isOpus == true,
            uncachedVibeCount: 0,
            isV5QuotaDepleted: model.settings.subscription?.usage?.isNegative == true
        )
    }

    init(model: GenerateModel) {
        self.model = model
        _promptDraft = State(initialValue: model.positivePrompt)
        let rawDims = model.selectedImageDimensions
        let alignedDims = ResolutionPreset.matching(width: rawDims.width, height: rawDims.height).dimensions
        let canMax = MaxEnhanceGeometry.canApplyMaxEnhance(
            model: model.selectedModel,
            inputWidth: alignedDims.width,
            inputHeight: alignedDims.height,
            isInfill: false
        )
        _scaleOption = State(initialValue: canMax ? .v5MaxEnhance : .scale15x)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("倍率", selection: $scaleOption) {
                        ForEach(availableScaleOptions, id: \.self) { option in
                            Text(scaleTitle(option)).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier(AccessibilityID.Enhance.scalePicker)
                }

                Section {
                    LabeledContent("输出尺寸") {
                        Text("\(previewOutputDimensions.width) × \(previewOutputDimensions.height)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                            .animation(transitionAnimation, value: previewOutputDimensions.width)
                    }

                    if scaleOption == .v5MaxEnhance && supportsMaxEnhance {
                        Picker("去模糊", selection: $selectedBlurSigma) {
                            ForEach(UpscaleRequest.blurSigmaPresets, id: \.self) { sigma in
                                if sigma == 0.0 {
                                    Text("自动").tag(sigma)
                                } else {
                                    Text(sigma, format: .number.precision(.fractionLength(2))).tag(sigma)
                                }
                            }
                        }
                    }
                }

                Section("增强强度") {
                    if !useCustomStrengthNoise {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                Text("档位")
                                    .fixedSize()
                                Spacer(minLength: 8)
                                magnitudeSegmentedPicker
                                    .frame(width: 220)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text("档位")
                                magnitudeSegmentedPicker
                            }
                        }
                    }

                    Toggle("自定义参数", isOn: $useCustomStrengthNoise)
                        .accessibilityIdentifier(AccessibilityID.Enhance.customStrengthToggle)

                    if useCustomStrengthNoise {
                        FormSliderRow(title: "重绘强度", value: $customStrength, range: 0.05...0.95, step: 0.05)
                        FormSliderRow(title: "附加噪声", value: $customNoise, range: 0.0...0.60, step: 0.05)
                    }

                    Toggle("色彩校正", isOn: $colorCorrect)
                }

                Section("提示词") {
                    TextField("微调提示词", text: $promptDraft, axis: .vertical)
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isPromptFocused)
                }
            }
            .animation(transitionAnimation, value: useCustomStrengthNoise)
            .animation(transitionAnimation, value: scaleOption)
            .navigationTitle("画面增强")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: magnitude) { _, newValue in
                customStrength = newValue.strength
                customNoise = newValue.noise
            }
            .onChange(of: isPromptFocused) { _, focused in
                if focused && selectedDetent != .large {
                    selectedDetent = .large
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: closeSheet)
                        .accessibilityIdentifier(AccessibilityID.Enhance.closeButton)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        isPromptFocused = false
                    }
                }
            }
            .safeAreaBar(edge: .bottom) {
                Button(action: submitEnhance) {
                    HStack(spacing: 8) {
                        Image(systemName: AppSymbols.enhance)
                            .font(.subheadline.weight(.semibold))
                        Text("开始增强")
                            .font(.headline)
                        if model.settings.hasSubscriptionMetrics {
                            HStack(spacing: 3) {
                                Image(systemName: AppSymbols.serverOfficial)
                                    .font(.caption2)
                                Text(estimatedAnlas == 0 ? "免费" : estimatedAnlas.formatted())
                                    .font(.caption.bold())
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(.white.opacity(0.22), in: .capsule)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(model.phase.selectedImage == nil || !model.supportsImg2ImgForActiveServer)
                .accessibilityIdentifier(AccessibilityID.Enhance.submitButton)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    private var magnitudeSegmentedPicker: some View {
        Picker("档位", selection: $magnitude) {
            ForEach(EnhanceMagnitude.allCases, id: \.self) { level in
                Text(level.rawValue.formatted()).tag(level)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func scaleTitle(_ option: EnhanceScaleOption) -> String {
        switch option {
        case .original: return String(localized: "原尺寸")
        case .scale15x: return "1.5x"
        case .v5MaxEnhance: return "V5 Max"
        }
    }

    private func submitEnhance() {
        isPromptFocused = false
        let chosenScale: EnhanceScaleOption =
            (scaleOption == .v5MaxEnhance && !supportsMaxEnhance) ? .scale15x : scaleOption
        dismiss()
        model.runEnhanceForSelectedImage(
            promptOverride: promptDraft,
            strength: effectiveStrength,
            noise: effectiveNoise,
            colorCorrect: colorCorrect,
            scaleOption: chosenScale,
            declaredBlurSigma: selectedBlurSigma == 0.0 ? nil : selectedBlurSigma
        )
    }

    private func closeSheet() {
        isPromptFocused = false
        dismiss()
    }
}

#if DEBUG
    #Preview {
        EnhanceSheet(model: GenerateModel.preview())
    }
#endif
