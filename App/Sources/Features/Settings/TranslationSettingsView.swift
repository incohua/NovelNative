import NovelCore
import SwiftUI
import Translation
import UIKit

/// 多引擎快速中译英配置页面：默认自动策略、二级指定引擎、Apple 离线语言包、百度翻译凭证与实时测速。
struct TranslationSettingsView: View {
    private enum FocusField: Hashable {
        case baiduAppID
        case baiduSecretKey
        case sampleText
    }

    @Bindable var model: TranslationSettingsModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sampleText = "银发少女"
    @State private var pasteFeedbackCount = 0
    @State private var saveFeedbackCount = 0
    @FocusState private var focusedField: FocusField?

    var body: some View {
        Form {
            Section("翻译策略") {
                NavigationLink {
                    TranslationEngineSelectionView(model: model)
                } label: {
                    LabeledContent("引擎选择") {
                        Text(model.strategySummary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if model.showsApplePackRow {
                    applePackRow
                        .transition(.opacity)
                }
            }

            Section("百度翻译") {
                LabeledContent("AppID") {
                    TextField("开放平台 AppID", text: $model.baiduAppID)
                        .keyboardType(.asciiCapable)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .baiduAppID)
                }

                HStack(spacing: 10) {
                    Text("密钥")
                    Spacer(minLength: 8)
                    SecureField("开放平台密钥", text: $model.baiduSecretKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .baiduSecretKey)
                    Button(action: pasteBaiduSecretFromClipboard) {
                        Image(systemName: AppSymbols.pasteboard)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .background(Color(.tertiarySystemFill), in: .circle)
                            .contentShape(.circle.inset(by: -6))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("粘贴百度密钥")
                }
                .sensoryFeedback(.success, trigger: pasteFeedbackCount)

                Button("保存百度凭证") {
                    focusedField = nil
                    withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                        model.saveBaiduCredentials()
                    }
                    saveFeedbackCount += 1
                }
                .sensoryFeedback(.success, trigger: saveFeedbackCount)
            }

            Section("连通性测试") {
                LabeledContent("中文词条") {
                    TextField("输入中文词条", text: $sampleText)
                        .multilineTextAlignment(.trailing)
                        .focused($focusedField, equals: .sampleText)
                }

                Button(action: runTranslationTest) {
                    HStack {
                        Text("测试翻译")
                            .foregroundStyle(.primary)
                        Spacer()
                        testStatusView
                    }
                }
                .disabled(model.testResult == .testing)
            }

            if let message = model.errorMessage {
                Section {
                    Text(message)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
            }
        }
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.showsApplePackRow)
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.testResult)
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.errorMessage)
        .navigationTitle("翻译引擎")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.refreshApplePackStatus()
        }
        .onAppear {
            Task {
                await model.refreshApplePackStatus()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task {
                await model.refreshApplePackStatus()
            }
        }
    }

    @ViewBuilder
    private var applePackRow: some View {
        HStack(spacing: 8) {
            Text("离线语言包")
            Spacer()
            if model.isPreparingApplePack {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("下载中")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .transition(.opacity)
            } else {
                switch model.applePackStatus {
                case .installed:
                    Text("已就绪")
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                case .supported:
                    Button("下载") {
                        withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                            model.requestApplePackDownload()
                        }
                    }
                    .buttonStyle(.borderless)
                    .transition(.opacity)
                case .unsupported:
                    Text("当前环境不支持")
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                case nil:
                    ProgressView()
                        .transition(.opacity)
                @unknown default:
                    Text("不可用")
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
        }
        .animation(AppMotion.snappy(reduceMotion: reduceMotion), value: model.isPreparingApplePack)
        .animation(AppMotion.snappy(reduceMotion: reduceMotion), value: model.applePackStatus)
    }

    @ViewBuilder
    private var testStatusView: some View {
        switch model.testResult {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
                .transition(.opacity)
        case .succeeded(let englishText, let engine, let milliseconds):
            HStack(spacing: 6) {
                Text(englishText)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if model.selectionMode == .automatic {
                    Text(TranslationEngineLabels.shortBadge(for: engine))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("\(milliseconds.formatted()) ms")
                    .font(.caption)
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(
                        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                        value: milliseconds
                    )
                    .foregroundStyle(.secondary)
            }
            .transition(.opacity)
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .transition(.opacity)
        }
    }

    private func pasteBaiduSecretFromClipboard() {
        if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
            !pasted.isEmpty
        {
            model.baiduSecretKey = pasted
            pasteFeedbackCount += 1
        }
    }

    private func runTranslationTest() {
        focusedField = nil
        Task {
            await model.testTranslation(sampleText: sampleText)
        }
    }
}

/// 翻译引擎选择二级页：在「自动」与指定首选引擎之间切换，手动指定时可配置失败自动降级。
private struct TranslationEngineSelectionView: View {
    @Bindable var model: TranslationSettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                selectionRow(
                    title: String(localized: "自动"),
                    isSelected: model.selectionMode == .automatic
                ) {
                    withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                        model.selectAutomatic()
                    }
                }
            }

            Section("指定引擎") {
                ForEach(TranslationEngineKind.allCases) { engine in
                    selectionRow(
                        title: TranslationEngineLabels.title(for: engine),
                        isSelected: model.selectionMode == .manual
                            && model.preferredEngine == engine
                    ) {
                        withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                            model.selectManualEngine(engine)
                        }
                    }
                }
            }

            if model.selectionMode == .manual {
                Section {
                    Toggle("失败时自动降级", isOn: $model.autoFallback)
                }
                .transition(.opacity)
            }
        }
        .settingsRegularContentWidth()
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.selectionMode)
        .navigationTitle("引擎选择")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func selectionRow(
        title: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: AppSymbols.copied)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

#if DEBUG
    #Preview {
        let model = TranslationSettingsModel.preview()
        model.load()
        return NavigationStack {
            TranslationSettingsView(model: model)
        }
    }
#endif
