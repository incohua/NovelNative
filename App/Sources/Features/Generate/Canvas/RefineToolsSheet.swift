import NovelCore
import SwiftUI

/// V5 2x 放大与 6 项画面精修工具面板（B4）：
/// 严格遵循 Apple HIG 原生 `Form` 与 Single Accent Fill 规范，全屏仅底部唯一主提交胶囊使用实心强调色，
/// 其动作与费用徽章 100% 对应当前选中的精修方式。
struct RefineToolsSheet: View {
    private enum RefineMode: Hashable {
        case director
        case upscale2x
    }

    private enum PromptFocus: Hashable {
        case emotion
        case colorize
    }

    @Bindable var model: GenerateModel
    @State private var mode: RefineMode = .director
    @State private var selectedTool: DirectorToolKind = .emotion
    @State private var selectedEmotion: DirectorEmotion = .shy
    @State private var emotionPrompt = ""
    @State private var effectStrength: Double = 3
    @State private var colorizePrompt = ""
    @State private var keepBubbles = false
    @State private var selectedBlurSigma: Double = 0.0
    @State private var selectedDetent: PresentationDetent = .medium
    @FocusState private var focusedPrompt: PromptFocus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var transitionAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.24)
    }

    private static let selectableTools: [(kind: DirectorToolKind, title: LocalizedStringKey, symbol: String)] = [
        (.emotion, "表情", AppSymbols.toolEmotion),
        (.colorize, "上色", AppSymbols.stylePreset),
        (.lineart, "线稿", AppSymbols.toolLineart),
        (.sketch, "草图", AppSymbols.toolSketch),
        (.backgroundRemoval, "去背景", AppSymbols.toolRemoveBackground),
        (.declutter, "去杂物", AppSymbols.toolDeclutter),
    ]

    private static let featuredEmotions: [DirectorEmotion] = [
        .happy,
        .shy,
        .irritated,
        .angry,
        .surprised,
        .neutral,
    ]

    private var sourceDimensions: (width: Int, height: Int) {
        model.selectedImageDimensions
    }

    private var isOpus: Bool {
        model.settings.subscription?.isOpus == true
    }

    private var resolvedDirectorKind: DirectorToolKind {
        (selectedTool == .declutter && keepBubbles) ? .declutterKeepBubbles : selectedTool
    }

    private var estimatedDirectorCost: Int {
        AnlasCalculator.estimateDirectorToolCost(
            kind: resolvedDirectorKind,
            width: sourceDimensions.width,
            height: sourceDimensions.height,
            isOpus: isOpus
        )
    }

    private var estimatedUpscaleCost: Int {
        AnlasCalculator.estimateUpscaleCost(
            width: sourceDimensions.width,
            height: sourceDimensions.height,
            isOpus: isOpus
        )
    }

    private var activeEstimatedCost: Int {
        mode == .upscale2x ? estimatedUpscaleCost : estimatedDirectorCost
    }

    private var exceedsUpscalePixelLimit: Bool {
        sourceDimensions.width * sourceDimensions.height > UpscaleRequest.maxInputPixels
    }

    private var canSubmit: Bool {
        guard model.phase.selectedImage != nil, model.supportsImageToolsForActiveServer else {
            return false
        }
        if mode == .upscale2x {
            return !exceedsUpscalePixelLimit
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("精修方式", selection: $mode) {
                        Text("画面精修").tag(RefineMode.director)
                        Text("2x 放大").tag(RefineMode.upscale2x)
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .accessibilityIdentifier(AccessibilityID.Refine.modePicker)

                    if mode == .director {
                        Picker("工具", selection: $selectedTool) {
                            ForEach(Self.selectableTools, id: \.kind) { item in
                                Label(item.title, systemImage: item.symbol)
                                    .tag(item.kind)
                            }
                        }
                        .accessibilityIdentifier(AccessibilityID.Refine.toolPicker)
                    } else {
                        let targetW = sourceDimensions.width * 2
                        let targetH = sourceDimensions.height * 2
                        LabeledContent("输出尺寸") {
                            Text(exceedsUpscalePixelLimit ? "超出尺寸上限" : "\(targetW) × \(targetH)")
                                .foregroundStyle(exceedsUpscalePixelLimit ? Color.orange : Color.secondary)
                                .monospacedDigit()
                        }

                        Picker("去模糊", selection: $selectedBlurSigma) {
                            ForEach(UpscaleRequest.blurSigmaPresets, id: \.self) { sigma in
                                if sigma == 0.0 {
                                    Text("自动").tag(sigma)
                                } else {
                                    Text(sigma, format: .number.precision(.fractionLength(2))).tag(sigma)
                                }
                            }
                        }
                        .disabled(exceedsUpscalePixelLimit)
                    }
                }

                if mode == .director {
                    directorToolOptionsSection
                }
            }
            .animation(transitionAnimation, value: mode)
            .animation(transitionAnimation, value: selectedTool)
            .navigationTitle("精修")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: mode) { _, newMode in
                if newMode == .upscale2x {
                    focusedPrompt = nil
                }
            }
            .onChange(of: selectedTool) { _, newTool in
                if newTool != .emotion && newTool != .colorize {
                    focusedPrompt = nil
                }
            }
            .onChange(of: focusedPrompt) { _, focused in
                if focused != nil && selectedDetent != .large {
                    selectedDetent = .large
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: closeSheet)
                        .accessibilityIdentifier(AccessibilityID.Refine.closeButton)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        focusedPrompt = nil
                    }
                }
            }
            .safeAreaBar(edge: .bottom) {
                Button(action: submitSelectedOperation) {
                    HStack(spacing: 8) {
                        Image(systemName: mode == .upscale2x ? AppSymbols.upscale : AppSymbols.sparkles)
                            .font(.subheadline.weight(.semibold))
                        Text(mode == .upscale2x ? "开始放大" : "开始处理")
                            .font(.headline)
                        if model.settings.hasSubscriptionMetrics && canSubmit {
                            HStack(spacing: 3) {
                                Image(systemName: AppSymbols.serverOfficial)
                                    .font(.caption2)
                                Text(activeEstimatedCost == 0 ? "免费" : activeEstimatedCost.formatted())
                                    .font(.caption.bold())
                                    .monospacedDigit()
                                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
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
                .disabled(!canSubmit)
                .accessibilityIdentifier(AccessibilityID.Refine.submitButton)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private var directorToolOptionsSection: some View {
        if selectedTool == .emotion {
            Section("表情选项") {
                emotionQuickChips
                Picker("全部表情", selection: $selectedEmotion) {
                    ForEach(DirectorEmotion.allCases, id: \.self) { emotion in
                        Text(NovelParameterLabels.directorEmotionTitle(emotion)).tag(emotion)
                    }
                }
                TextField("补充表情词（可选）", text: $emotionPrompt)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedPrompt, equals: .emotion)
                FormSliderRow(
                    title: "改动强度",
                    value: $effectStrength,
                    range: 0...5,
                    step: 1,
                    fractionLength: 0
                )
            }
            .transition(.opacity)
        } else if selectedTool == .colorize {
            Section("上色选项") {
                TextField("配色提示词（可选）", text: $colorizePrompt)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedPrompt, equals: .colorize)
                FormSliderRow(
                    title: "改动强度",
                    value: $effectStrength,
                    range: 0...5,
                    step: 1,
                    fractionLength: 0
                )
            }
            .transition(.opacity)
        } else if selectedTool == .declutter {
            Section("去杂物选项") {
                Toggle("保留对话框气泡", isOn: $keepBubbles)
            }
            .transition(.opacity)
        }
    }

    private var emotionQuickChips: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 68), spacing: 8)],
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(Self.featuredEmotions, id: \.self) { emotion in
                let isSelected = selectedEmotion == emotion
                Button {
                    withAnimation(transitionAnimation) {
                        selectedEmotion = emotion
                    }
                } label: {
                    Text(NovelParameterLabels.directorEmotionTitle(emotion))
                        .font(.footnote.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                            in: .capsule
                        )
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }

    private func submitSelectedOperation() {
        focusedPrompt = nil
        dismiss()
        switch mode {
        case .upscale2x:
            model.upscaleSelectedImage(
                declaredBlurSigma: selectedBlurSigma == 0.0 ? nil : selectedBlurSigma
            )
        case .director:
            let mappedDefry = AugmentImageRequest.defry(fromEffectStrength: Int(effectStrength.rounded()))
            model.runDirectorTool(
                kind: selectedTool,
                emotion: selectedEmotion,
                emotionPrompt: emotionPrompt,
                colorizePrompt: colorizePrompt,
                defry: mappedDefry,
                keepBubbles: keepBubbles
            )
        }
    }

    private func closeSheet() {
        focusedPrompt = nil
        dismiss()
    }
}

#if DEBUG
    #Preview {
        RefineToolsSheet(model: GenerateModel.preview())
    }
#endif
