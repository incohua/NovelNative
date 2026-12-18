import NovelCore
import SwiftUI

/// 设置 -> 本地放大模型二级页：与 `CatalogSettingsView` 同构，支持按需下载、取消、单模型删除与空间释放。
struct LocalUpscaleModelsSettingsView: View {
    @Bindable var model: LocalUpscaleModelsSettingsModel
    @State private var isConfirmingClearAll = false
    @State private var removeFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            Section("放大模型") {
                ForEach(LocalUpscalerModelCatalog.upscalerSpecs) { spec in
                    modelRow(for: spec)
                }
            }

            Section("降噪模型") {
                modelRow(for: LocalUpscalerModelCatalog.denoiserSpec)
            }

            if model.hasAnyInstalledModel {
                Section("存储") {
                    LabeledContent("已占用空间") {
                        Text(model.totalInstalledBytes, format: .byteCount(style: .file))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    }

                    Button("清空本地模型", role: .destructive) {
                        isConfirmingClearAll = true
                    }
                }
            }

            if let message = model.errorMessage {
                Section {
                    Text(message)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
            }
        }
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.errorMessage)
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.hasAnyInstalledModel)
        .navigationTitle("本地放大模型")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.impact(weight: .medium), trigger: removeFeedbackCount)
        .alert("清空本地模型", isPresented: $isConfirmingClearAll) {
            Button("清空", role: .destructive) {
                Task {
                    await model.removeAll()
                    removeFeedbackCount += 1
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除全部已下载的本地放大与去噪模型，后续使用时可随时重新下载。")
        }
        .task {
            await model.refreshStatuses()
        }
    }

    private func modelRow(for spec: LocalUpscalerModelSpec) -> some View {
        let status = model.status(for: spec.id)
        return HStack(spacing: 10) {
            Label(
                LocalUpscaleLabels.modelDisplayName(spec.id),
                systemImage: spec.id.isDenoiser ? AppSymbols.sparkles : AppSymbols.upscale
            )
            .foregroundStyle(.primary)

            Spacer()

            HStack(spacing: 10) {
                switch status {
                case .notInstalled, .failed:
                    Button {
                        withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                            model.download(spec.id)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: AppSymbols.downloadPack)
                            Text(spec.archiveSizeBytes, format: .byteCount(style: .file))
                                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                        }
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                    }
                    .buttonStyle(.borderless)
                    .transition(.opacity)

                case .downloading(let progress, _, _):
                    HStack(spacing: 8) {
                        ProgressView(value: progress)
                            .frame(width: 72)
                        Text(progress, format: .percent.precision(.fractionLength(0)))
                            .font(.footnote)
                            .monospacedDigit()
                            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                            .foregroundStyle(.secondary)
                        Button {
                            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                                model.cancelDownload(spec.id)
                            }
                        } label: {
                            Image(systemName: AppSymbols.clearCircle)
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(.circle.inset(by: -8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消下载")
                    }
                    .transition(.opacity)

                case .verifying:
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("校验中")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)

                case .installed(let bytes):
                    Menu {
                        Button("删除模型", systemImage: AppSymbols.delete, role: .destructive) {
                            Task {
                                await model.remove(spec.id)
                                removeFeedbackCount += 1
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(bytes, format: .byteCount(style: .file))
                                .foregroundStyle(Color(.secondaryLabel))
                                .monospacedDigit()
                                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                            Image(systemName: AppSymbols.chevronUpDown)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                        .contentShape(.rect)
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle().inset(by: -4))
                    .menuOrder(.fixed)
                    .transition(.opacity)
                }
            }
            .animation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2), value: status)
        }
    }
}

#if DEBUG
    #Preview {
        NavigationStack {
            LocalUpscaleModelsSettingsView(
                model: LocalUpscaleModelsSettingsModel(
                    modelStore: InMemoryLocalUpscalerModelStore(installedIDs: [.hfa2kSpan2x])
                )
            )
        }
    }
#endif
