import NovelCore
import SwiftUI

/// 本地算力图像放大半屏面板（工作台与图库大图检视器单源复用）：
/// 严格遵循 Apple HIG 原生 `Form`、`.medium/.large` 渐进披露、Single Accent Fill 与确定性进度契约。
struct LocalUpscaleSheet: View {
    @Bindable var model: LocalUpscaleSessionModel
    let onCompleted: (LocalUpscaleOutput) -> Void

    @State private var selectedDetent: PresentationDetent = .medium
    @State private var errorFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    private var transitionAnimation: Animation {
        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.22)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("放大倍率", selection: $model.scale) {
                        ForEach(LocalUpscaleScale.allCases) { scale in
                            Text(scale.label).tag(scale)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier(AccessibilityID.LocalUpscale.scalePicker)
                }
                .disabled(model.phase.isRunning)

                Section {
                    Picker("模型", selection: $model.preset) {
                        ForEach(LocalUpscalePreset.allCases) { preset in
                            Text(LocalUpscaleLabels.presetTitle(preset)).tag(preset)
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.LocalUpscale.presetPicker)

                    HStack(spacing: 12) {
                        Text("降噪")
                        Spacer(minLength: 8)
                        Picker("降噪", selection: $model.denoiseLevel) {
                            ForEach(LocalUpscaleDenoiseLevel.allCases) { level in
                                Text(LocalUpscaleLabels.denoiseTitle(level)).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 210)
                        .accessibilityIdentifier(AccessibilityID.LocalUpscale.denoisePicker)
                    }

                    LabeledContent("输出尺寸") {
                        Text(
                            model.exceedsDeviceLimit
                                ? String(localized: "超出设备上限")
                                : "\(model.outputWidth) × \(model.outputHeight)"
                        )
                        .foregroundStyle(model.exceedsDeviceLimit ? Color.orange : Color.secondary)
                        .monospacedDigit()
                        .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    }
                }
                .disabled(model.phase.isRunning)

                if !model.missingModelSpecs.isEmpty {
                    Section("需下载模型") {
                        ForEach(model.missingModelSpecs) { spec in
                            missingModelRow(for: spec)
                        }
                    }
                    .transition(.opacity)
                }

                if case .failed(let message) = model.phase {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .transition(.opacity)
                    }
                }
            }
            .animation(transitionAnimation, value: model.missingModelSpecs.map(\.id))
            .animation(transitionAnimation, value: model.phase)
            .navigationTitle("本地放大")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", action: closeSheet)
                        .accessibilityIdentifier(AccessibilityID.LocalUpscale.closeButton)
                }
            }
            .safeAreaBar(edge: .bottom) {
                bottomActionBar
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
            }
        }
        .interactiveDismissDisabled(model.phase.isRunning)
        .presentationSizing(.form)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.error, trigger: errorFeedbackCount)
        .onChange(of: model.phase) { _, newPhase in
            if case .failed = newPhase {
                errorFeedbackCount += 1
            }
        }
        .task {
            await model.refreshModelStatuses()
        }
    }

    private func missingModelRow(for spec: LocalUpscalerModelSpec) -> some View {
        HStack(spacing: 10) {
            Label(LocalUpscaleLabels.modelDisplayName(spec.id), systemImage: AppSymbols.downloadPack)
                .foregroundStyle(.primary)
            Spacer()
            Text(spec.archiveSizeBytes, format: .byteCount(style: .file))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private var bottomActionBar: some View {
        switch model.phase {
        case .idle, .failed:
            let needsDownload = !model.missingModelSpecs.isEmpty
            Button(action: startUpscale) {
                HStack(spacing: 8) {
                    Image(systemName: needsDownload ? AppSymbols.downloadPack : AppSymbols.upscale)
                        .font(.subheadline.weight(.semibold))
                    Text(needsDownload ? "下载并放大" : "开始放大")
                        .font(.headline)
                    if needsDownload && model.missingDownloadBytes > 0 {
                        Text(model.missingDownloadBytes, format: .byteCount(style: .file))
                            .font(.caption.bold())
                            .monospacedDigit()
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
            .disabled(!model.canStart)
            .accessibilityIdentifier(AccessibilityID.LocalUpscale.submitButton)
            .transition(.opacity)

        case .downloadingModels(let modelTitle, let progress):
            runningProgressBar(
                title: String(localized: "下载 \(modelTitle)"),
                progress: progress
            )

        case .preparingModel:
            runningProgressBar(
                title: String(localized: "准备模型"),
                progress: nil
            )

        case .processing(let stage, let progress):
            runningProgressBar(
                title: LocalUpscaleLabels.stageTitle(stage),
                progress: progress
            )
        }
    }

    private func runningProgressBar(title: String, progress: Double?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let progress {
                        Text(progress, format: .percent.precision(.fractionLength(0)))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    }
                }
                if let progress {
                    ProgressView(value: min(max(progress, 0), 1))
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }

            Button("取消", action: model.cancel)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)
                .accessibilityIdentifier(AccessibilityID.LocalUpscale.cancelButton)
        }
        .transition(.opacity)
    }

    private func startUpscale() {
        model.start { output in
            onCompleted(output)
            dismiss()
        }
    }

    private func closeSheet() {
        if model.phase.isRunning {
            model.cancel()
        }
        dismiss()
    }
}

#if DEBUG
    #Preview {
        let store = InMemoryLocalUpscalerModelStore(installedIDs: [.hfa2kSpan2x])
        let model = LocalUpscaleSessionModel(
            target: LocalUpscaleTarget(
                sourceData: Data(),
                width: 832,
                height: 1_216,
                preferredOutputFormat: .png
            ),
            modelStore: store,
            engine: PreviewLocalUpscalerEngine(),
            userDefaults: UserDefaults(suiteName: "preview.localUpscale") ?? .standard,
            backgroundGuard: .noop()
        )
        LocalUpscaleSheet(model: model) { _ in }
    }
#endif
