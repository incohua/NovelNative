import NovelCore
import SwiftUI
import UIKit

/// AI 大模型配置新增与编辑面板：配置接口地址、钥匙串密钥、拉取模型列表、连接测试与推理参数。
struct LLMProfileEditorSheet: View {
    private enum FocusField: Hashable {
        case name
        case baseURL
        case apiKey
        case modelID
    }

    @Bindable var model: LLMSettingsModel
    @State private var draft: LLMProfileDraft
    @State private var isModelPickerPresented = false
    @State private var pasteFeedbackCount = 0
    @FocusState private var focusedField: FocusField?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: LLMSettingsModel, draft: LLMProfileDraft) {
        self.model = model
        _draft = State(initialValue: draft)
    }

    private var maxTokensBinding: Binding<Int> {
        Binding(
            get: { draft.maxTokens },
            set: { newValue in
                focusedField = nil
                withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18)) {
                    draft.maxTokens = newValue
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("连接") {
                    LabeledContent("名称") {
                        TextField("DeepSeek / OpenRouter", text: $draft.name)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .name)
                    }

                    LabeledContent("地址") {
                        TextField("https://api.openai.com/v1", text: $draft.baseURLString)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .baseURL)
                    }

                    HStack(spacing: 10) {
                        Text("API Key")
                        Spacer(minLength: 8)
                        SecureField("sk-…", text: $draft.apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .apiKey)
                        Button(action: pasteAPIKeyFromClipboard) {
                            Image(systemName: AppSymbols.pasteboard)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .background(Color(.tertiarySystemFill), in: .circle)
                                .contentShape(.circle.inset(by: -6))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("粘贴 API Key")
                    }
                    .sensoryFeedback(.success, trigger: pasteFeedbackCount)
                }

                Section("模型") {
                    LabeledContent("模型 ID") {
                        TextField("gpt-4o-mini", text: $draft.modelID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .modelID)
                    }

                    Button(action: triggerFetchModels) {
                        HStack {
                            Text("获取模型列表")
                                .foregroundStyle(.primary)
                            Spacer()
                            if model.isFetchingModels {
                                ProgressView()
                                    .transition(.opacity)
                            } else if !model.fetchedModels.isEmpty {
                                Text("\(model.fetchedModels.count.formatted()) 个")
                                    .monospacedDigit()
                                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                                    .animation(
                                        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                                        value: model.fetchedModels.count
                                    )
                                    .foregroundStyle(.secondary)
                                    .transition(.opacity)
                            }
                        }
                    }
                    .disabled(model.isFetchingModels)

                    Button(action: runConnectionTest) {
                        HStack {
                            Text("测试连接")
                                .foregroundStyle(.primary)
                            Spacer()
                            connectionStatusView
                        }
                    }
                    .disabled(model.connectionTestResult == .testing)
                }

                Section("推理参数") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Temperature")
                            Spacer()
                            Text(draft.temperature, format: .number.precision(.fractionLength(1)))
                                .monospacedDigit()
                                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                                .animation(
                                    AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.16),
                                    value: draft.temperature
                                )
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: $draft.temperature,
                            in: LLMProfile.temperatureRange,
                            step: 0.1
                        )
                        .accessibilityLabel("Temperature")
                    }

                    Stepper(
                        value: maxTokensBinding,
                        in: LLMProfile.maxTokensRange,
                        step: 128
                    ) {
                        HStack {
                            Text("Max Tokens")
                            Spacer()
                            Text(draft.maxTokens.formatted())
                                .monospacedDigit()
                                .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                                .animation(
                                    AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.18),
                                    value: draft.maxTokens
                                )
                                .foregroundStyle(.secondary)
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

                if !draft.isNew {
                    Section {
                        Button("删除配置", role: .destructive, action: deleteCurrentProfile)
                    }
                }
            }
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.isFetchingModels)
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.connectionTestResult)
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.errorMessage)
            .navigationTitle(draft.isNew ? "添加 AI 模型" : "编辑 AI 模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: cancelEditing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: saveChanges)
                }
            }
            .navigationDestination(isPresented: $isModelPickerPresented) {
                LLMModelPickerSheet(
                    models: model.fetchedModels,
                    selectedModelID: draft.modelID
                ) { picked in
                    draft.modelID = picked
                }
            }
        }
        .presentationSizing(.form)
    }

    @ViewBuilder
    private var connectionStatusView: some View {
        switch model.connectionTestResult {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView()
                .transition(.opacity)
        case .succeeded(let milliseconds):
            HStack(spacing: 6) {
                Text("\(milliseconds.formatted()) ms")
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(
                        AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2),
                        value: milliseconds
                    )
                    .foregroundStyle(.secondary)
                Image(systemName: AppSymbols.copied)
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
            }
            .transition(.opacity)
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .transition(.opacity)
        }
    }

    private func pasteAPIKeyFromClipboard() {
        if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
            !pasted.isEmpty
        {
            draft.apiKey = pasted
            pasteFeedbackCount += 1
        }
    }

    private func triggerFetchModels() {
        focusedField = nil
        Task {
            if await model.fetchModels(for: draft) {
                isModelPickerPresented = true
            }
        }
    }

    private func runConnectionTest() {
        focusedField = nil
        Task {
            await model.testConnection(for: draft)
        }
    }

    private func cancelEditing() {
        focusedField = nil
        model.activeDraft = nil
        dismiss()
    }

    private func saveChanges() {
        focusedField = nil
        let saved = withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
            model.saveDraft(draft)
        }
        if saved {
            dismiss()
        }
    }

    private func deleteCurrentProfile() {
        focusedField = nil
        model.deleteProfile(id: draft.id)
        dismiss()
    }
}

#if DEBUG
    #Preview {
        LLMProfileEditorSheet(model: LLMSettingsModel.preview(), draft: .newProfile())
    }
#endif
