import NovelCore
import SwiftUI
import UIKit

/// 首次无 Token 接入引导页（D3）。
struct OnboardingView: View {
    private enum OnboardingMode: Hashable {
        case official
        case custom
    }

    private enum FocusField: Hashable {
        case customName
        case customURL
        case token
    }

    @Bindable var model: SettingsModel
    let onFinish: () -> Void

    @State private var mode: OnboardingMode = .official
    @State private var customStyle: ServerAPIStyle = .novelAI
    @State private var customName = ""
    @State private var customURL = "https://"
    @State private var token = ""
    @State private var pasteFeedbackCount = 0
    @FocusState private var focusedField: FocusField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var modeSelection: Binding<OnboardingMode> {
        Binding(
            get: { mode },
            set: { newValue in
                guard mode != newValue else { return }
                focusedField = nil
                resetConnectionTestResult()
                withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                    mode = newValue
                }
            }
        )
    }

    private var customStyleSelection: Binding<ServerAPIStyle> {
        Binding(
            get: { customStyle },
            set: { newValue in
                guard customStyle != newValue else { return }
                resetConnectionTestResult()
                withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                    customStyle = newValue
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 28) {
                    VStack(spacing: 14) {
                        Image(systemName: AppSymbols.sparkles)
                            .font(.largeTitle)
                            .foregroundStyle(.white)
                            .frame(width: 76, height: 76)
                            .background(Color.accentColor.gradient, in: .rect(cornerRadius: 20))
                            .accessibilityHidden(true)

                        Text("NovelNative")
                            .font(.title2.bold())
                    }
                    .padding(.top, 36)

                    VStack(spacing: 14) {
                        Picker("服务类型", selection: modeSelection) {
                            Text("官方服务").tag(OnboardingMode.official)
                            Text("自定义服务").tag(OnboardingMode.custom)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier(AccessibilityID.Onboarding.modePicker)

                        if mode == .custom {
                            VStack(spacing: 14) {
                                Picker("协议", selection: customStyleSelection) {
                                    Text("NovelAI").tag(ServerAPIStyle.novelAI)
                                    Text("OpenAI /v1").tag(ServerAPIStyle.openAIImages)
                                }
                                .pickerStyle(.segmented)

                                VStack(spacing: 0) {
                                    TextField("服务器名称", text: $customName)
                                        .focused($focusedField, equals: .customName)
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 48)
                                    Divider()
                                        .padding(.leading, 16)
                                    TextField(
                                        customStyle == .openAIImages
                                            ? "https://example.com/v1"
                                            : "https://example.com/novelai",
                                        text: $customURL
                                    )
                                    .keyboardType(.URL)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .focused($focusedField, equals: .customURL)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 48)
                                    .onChange(of: customURL) { _, newValue in
                                        resetConnectionTestResult()
                                        let lower = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                            .lowercased()
                                        if lower.hasSuffix("/v1") || lower.hasSuffix("/v1/") {
                                            withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                                customStyle = .openAIImages
                                            }
                                        } else if lower.hasSuffix("/novelai") || lower.hasSuffix("/novelai/") {
                                            withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                                                customStyle = .novelAI
                                            }
                                        }
                                    }
                                }
                                .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                            }
                            .transition(.opacity)
                        }

                        HStack(spacing: 10) {
                            SecureField(
                                mode == .official ? "Persistent Token (pst-…)" : "API Token",
                                text: $token
                            )
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: .token)
                            .accessibilityIdentifier(AccessibilityID.Onboarding.tokenField)
                            .onChange(of: token) { _, _ in
                                resetConnectionTestResult()
                            }
                            Button(action: pasteFromClipboard) {
                                Image(systemName: AppSymbols.pasteboard)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, height: 34)
                                    .background(Color(.tertiarySystemFill), in: .circle)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("粘贴 Token")
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 52)
                        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                        .sensoryFeedback(.success, trigger: pasteFeedbackCount)

                        Button(action: runConnectionTest) {
                            HStack(spacing: 10) {
                                Text("测试连接")
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                connectionStatusView
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 50)
                            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))
                            .contentShape(.rect(cornerRadius: 16))
                        }
                        .buttonStyle(.plain)
                        .disabled(
                            model.connectionTestResult == .testing
                                || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )

                        if let errorMessage = model.errorMessage {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                                .transition(.opacity)
                        }

                        Button(action: submitOnboarding) {
                            Text("继续")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier(AccessibilityID.Onboarding.continueButton)
                    }
                    .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.errorMessage)
                    .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.connectionTestResult)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .background(Color(.systemGroupedBackground))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("稍后", action: skipOnboarding)
                        .accessibilityIdentifier(AccessibilityID.Onboarding.skipButton)
                }
            }
            .onAppear {
                model.connectionTestResult = .idle
            }
            .onDisappear {
                model.connectionTestResult = .idle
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
                Image(systemName: AppSymbols.copied)
                    .font(.footnote.weight(.bold))
                Text("连接成功")
                    .font(.footnote.weight(.medium))
                Text("\(milliseconds.formatted()) ms")
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
            }
            .foregroundStyle(.green)
            .lineLimit(1)
            .transition(.opacity)
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .transition(.opacity)
        }
    }

    private func resetConnectionTestResult() {
        if model.connectionTestResult != .idle {
            model.connectionTestResult = .idle
        }
    }

    private func buildCurrentDraft() -> ServerEditorDraft {
        switch mode {
        case .official:
            return .official(existingToken: token)
        case .custom:
            return ServerEditorDraft(
                id: UUID(),
                kind: .custom,
                isNewCustomServer: true,
                apiStyle: customStyle,
                name: customName,
                baseURLString: customURL,
                token: token
            )
        }
    }

    private func runConnectionTest() {
        focusedField = nil
        let draft = buildCurrentDraft()
        Task {
            await model.testConnection(for: draft)
        }
    }

    private func pasteFromClipboard() {
        if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
            !pasted.isEmpty
        {
            token = pasted
            pasteFeedbackCount += 1
        }
    }

    private func skipOnboarding() {
        focusedField = nil
        onFinish()
    }

    private func submitOnboarding() {
        focusedField = nil
        let draft = buildCurrentDraft()

        let saved = withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
            model.saveDraft(draft)
        }
        if saved {
            Task {
                await model.refreshSubscription(silent: !model.isOfficialSelected)
            }
            onFinish()
        }
    }
}

#if DEBUG
    #Preview {
        OnboardingView(model: SettingsModel.preview(), onFinish: {})
    }
#endif
