import NovelCore
import SwiftUI
import UIKit

/// 服务器新增与编辑面板（D2）。
struct ServerEditorSheet: View {
    private enum FocusField: Hashable {
        case name
        case baseURL
        case token
    }

    @Bindable var model: SettingsModel
    @State private var draft: ServerEditorDraft
    @State private var pasteFeedbackCount = 0
    @FocusState private var focusedField: FocusField?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: SettingsModel, draft: ServerEditorDraft) {
        self.model = model
        _draft = State(initialValue: draft)
    }

    private var apiStyleSelection: Binding<ServerAPIStyle> {
        Binding(
            get: { draft.apiStyle },
            set: { newValue in
                guard draft.apiStyle != newValue else { return }
                withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                    draft.apiStyle = newValue
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if draft.kind == .official {
                        LabeledContent("名称", value: draft.name)
                        LabeledContent("地址", value: draft.baseURLString)
                    } else {
                        Picker("协议", selection: apiStyleSelection) {
                            Text("NovelAI").tag(ServerAPIStyle.novelAI)
                            Text("OpenAI /v1").tag(ServerAPIStyle.openAIImages)
                        }

                        LabeledContent("名称") {
                            TextField("自建节点", text: $draft.name)
                                .multilineTextAlignment(.trailing)
                                .focused($focusedField, equals: .name)
                        }
                        LabeledContent("地址") {
                            TextField(
                                draft.apiStyle == .openAIImages
                                    ? "https://example.com/v1"
                                    : "https://example.com/novelai",
                                text: $draft.baseURLString
                            )
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .baseURL)
                            .onChange(of: draft.baseURLString) { _, newValue in
                                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                                if trimmed.hasSuffix("/v1") || trimmed.hasSuffix("/v1/") {
                                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                        draft.apiStyle = .openAIImages
                                    }
                                } else if trimmed.hasSuffix("/novelai") || trimmed.hasSuffix("/novelai/") {
                                    withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                        draft.apiStyle = .novelAI
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Text("API Token")
                        Spacer(minLength: 8)
                        SecureField(draft.kind == .official ? "pst-…" : "Token", text: $draft.token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .token)
                        Button(action: pasteTokenFromClipboard) {
                            Image(systemName: AppSymbols.pasteboard)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .background(Color(.tertiarySystemFill), in: .circle)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("粘贴 Token")
                    }
                    .sensoryFeedback(.success, trigger: pasteFeedbackCount)
                }

                Section {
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

                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .transition(.opacity)
                    }
                }

                if draft.kind == .custom && !draft.isNewCustomServer {
                    Section {
                        Button("删除服务器", role: .destructive, action: deleteCurrentServer)
                    }
                }
            }
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.connectionTestResult)
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.errorMessage)
            .navigationTitle("服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: cancelEditing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: saveChanges)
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

    private func pasteTokenFromClipboard() {
        if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
            !pasted.isEmpty
        {
            draft.token = pasted
            pasteFeedbackCount += 1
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
        model.activeEditorDraft = nil
        dismiss()
    }

    private func saveChanges() {
        focusedField = nil
        let saved = withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
            model.saveDraft(draft)
        }
        if saved {
            Task {
                await model.refreshSubscription(silent: !model.isOfficialSelected)
            }
            dismiss()
        }
    }

    private func deleteCurrentServer() {
        focusedField = nil
        model.deleteServer(id: draft.id)
        if model.supportsSubscriptionForActiveProfile && model.hasConfiguredActiveToken {
            Task {
                await model.refreshSubscription(silent: !model.isOfficialSelected)
            }
        }
        dismiss()
    }
}

#if DEBUG
    #Preview {
        ServerEditorSheet(model: SettingsModel.preview(), draft: .newCustom())
    }
#endif
