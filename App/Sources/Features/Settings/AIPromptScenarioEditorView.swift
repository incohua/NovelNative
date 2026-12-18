import NovelCore
import SwiftUI

/// 单个内置 AI 场景的系统指令编辑页：支持查看内置原文、填入编辑区微调、保存覆写与一键恢复默认。
struct AIPromptScenarioEditorView: View {
    @Bindable var model: LLMSettingsModel
    let scenario: AIPromptScenario

    @State private var draftText: String
    @State private var isDefaultExpanded = false
    @State private var errorMessage: String?
    @FocusState private var isEditorFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: LLMSettingsModel, scenario: AIPromptScenario) {
        self.model = model
        self.scenario = scenario
        _draftText = State(initialValue: model.promptConfiguration.customOverride(for: scenario) ?? "")
    }

    private var savedOverride: String {
        model.promptConfiguration.customOverride(for: scenario) ?? ""
    }

    private var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        trimmedDraft != savedOverride
    }

    private var isSavedOverridden: Bool {
        !savedOverride.isEmpty
    }

    private var hasAnyOverrideText: Bool {
        !trimmedDraft.isEmpty || isSavedOverridden
    }

    private var builtInDefaultPrompt: String {
        scenario.defaultSystemPrompt(isNegative: false)
    }

    var body: some View {
        Form {
            Section("自定义指令") {
                TextField(
                    "留空使用内置默认指令",
                    text: $draftText,
                    axis: .vertical
                )
                .lineLimit(6...14)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($isEditorFocused)

                if hasAnyOverrideText {
                    Button(
                        isSavedOverridden ? "恢复默认" : "清空草稿",
                        systemImage: isSavedOverridden ? AppSymbols.resetDefault : AppSymbols.delete,
                        role: .destructive
                    ) {
                        resetToDefault()
                    }
                    .transition(.opacity)
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
            }

            Section {
                DisclosureGroup("内置默认指令", isExpanded: $isDefaultExpanded) {
                    Text(builtInDefaultPrompt)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.vertical, 4)

                    Button("填入编辑区", systemImage: AppSymbols.copy) {
                        copyDefaultIntoDraft()
                    }
                }
            }
        }
        .settingsRegularContentWidth()
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: hasAnyOverrideText)
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: errorMessage)
        .navigationTitle(AIPromptLabels.scenarioTitle(scenario))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: saveOverride)
                    .disabled(!hasUnsavedChanges)
            }
        }
    }

    private func copyDefaultIntoDraft() {
        withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
            draftText = builtInDefaultPrompt
            errorMessage = nil
        }
        isEditorFocused = true
    }

    private func resetToDefault() {
        isEditorFocused = false
        guard isSavedOverridden else {
            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                draftText = ""
                errorMessage = nil
            }
            return
        }
        if model.resetScenarioOverride(for: scenario) {
            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                draftText = ""
                errorMessage = nil
            }
        } else {
            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                errorMessage = model.promptErrorMessage ?? String(localized: "保存失败，请重试")
            }
        }
    }

    private func saveOverride() {
        isEditorFocused = false
        if model.setScenarioOverride(draftText, for: scenario) {
            errorMessage = nil
            dismiss()
        } else {
            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                errorMessage = model.promptErrorMessage ?? String(localized: "保存失败，请重试")
            }
        }
    }
}

#if DEBUG
    #Preview {
        let model = LLMSettingsModel.preview()
        model.load()
        return NavigationStack {
            AIPromptScenarioEditorView(model: model, scenario: .refine)
        }
    }
#endif
