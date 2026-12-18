import NovelCore
import SwiftUI

/// 设置 -> 词库与预测页面：管理 Danbooru 在线补全与按需扩展词库数据包。
struct CatalogSettingsView: View {
    @Bindable var model: CatalogPacksSettingsModel
    @State private var removeFeedbackCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        List {
            Section("在线补全") {
                Toggle(isOn: $model.danbooruAutocompleteEnabled) {
                    Label("Danbooru 在线补全", systemImage: AppSymbols.onlineAutocomplete)
                }
            }

            Section("离线数据包") {
                dataPackRow(
                    title: "完整词库",
                    removeActionTitle: "删除完整词库",
                    systemImage: AppSymbols.catalog,
                    status: model.fullCatalogPackStatus,
                    archiveBytes: model.fullCatalogArchiveBytes,
                    onDownload: model.downloadFullCatalogPack,
                    onCancel: model.cancelFullCatalogPackDownload,
                    onRemove: triggerRemoveFullCatalog
                )

                dataPackRow(
                    title: "中文词典",
                    removeActionTitle: "删除中文词典",
                    systemImage: AppSymbols.dictionary,
                    status: model.zhDictionaryPackStatus,
                    archiveBytes: model.zhDictionaryArchiveBytes,
                    onDownload: model.downloadZhDictionaryPack,
                    onCancel: model.cancelZhDictionaryPackDownload,
                    onRemove: triggerRemoveZhDictionary
                )

                dataPackRow(
                    title: "预测词包",
                    removeActionTitle: "删除共现预测词包",
                    systemImage: AppSymbols.sparkles,
                    status: model.cooccurrencePackStatus,
                    archiveBytes: model.cooccurrenceArchiveBytes,
                    onDownload: model.downloadCooccurrencePack,
                    onCancel: model.cancelCooccurrencePackDownload,
                    onRemove: triggerRemoveCooccurrence
                )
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
        .navigationTitle("词库与预测")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.impact(weight: .medium), trigger: removeFeedbackCount)
        .task {
            await model.refreshStatuses()
        }
    }

    private func dataPackRow(
        title: LocalizedStringKey,
        removeActionTitle: LocalizedStringKey,
        systemImage: String,
        status: CooccurrenceDataPackStatus,
        archiveBytes: Int64,
        onDownload: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.primary)

            Spacer()

            HStack(spacing: 10) {
                switch status {
                case .notInstalled, .failed:
                    Button {
                        withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                            onDownload()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: AppSymbols.downloadPack)
                            Text(archiveBytes, format: .byteCount(style: .file))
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
                                onCancel()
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

                case .installed(let bytes, _):
                    Menu {
                        Button(removeActionTitle, systemImage: AppSymbols.delete, role: .destructive, action: onRemove)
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

    private func triggerRemoveFullCatalog() {
        removeFeedbackCount += 1
        Task {
            await model.removeFullCatalogPack()
        }
    }

    private func triggerRemoveZhDictionary() {
        removeFeedbackCount += 1
        Task {
            await model.removeZhDictionaryPack()
        }
    }

    private func triggerRemoveCooccurrence() {
        removeFeedbackCount += 1
        Task {
            await model.removeCooccurrencePack()
        }
    }
}

#if DEBUG
    #Preview {
        NavigationStack {
            CatalogSettingsView(model: SettingsModel.preview().catalogPacks)
        }
    }
#endif
