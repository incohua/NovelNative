import NovelCore
import SwiftUI

/// 新增或编辑自定义 AI 指令预设的半屏表单（支持文本提示词与看图反推两类）。
struct AIPromptPresetEditorSheet: View {
    private enum FocusField: Hashable {
        case name
        case systemPrompt
    }

    @Bindable var model: LLMSettingsModel
    let existingPreset: AIPromptPreset?

    @State private var name: String
    @State private var kind: AIPromptPresetKind
    @State private var systemPrompt: String
    @State private var errorMessage: String?
    @State private var deleteFeedbackCount = 0
    @FocusState private var focusedField: FocusField?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: LLMSettingsModel,
        existingPreset: AIPromptPreset?,
        initialKind: AIPromptPresetKind
    ) {
        self.model = model
        self.existingPreset = existingPreset
        _name = State(initialValue: existingPreset?.name ?? "")
        _kind = State(initialValue: existingPreset?.kind ?? initialKind)
        _systemPrompt = State(initialValue: existingPreset?.systemPrompt ?? "")
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("名称") {
                        TextField("例如：转为厚涂油画", text: $name)
                            .multilineTextAlignment(.trailing)
                            .focused($focusedField, equals: .name)
                    }

                    Picker("适用场景", selection: $kind) {
                        ForEach(AIPromptPresetKind.allCases, id: \.self) { option in
                            Text(AIPromptLabels.presetKindTitle(option))
                                .tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("系统指令") {
                    TextField(
                        "输入系统指令…",
                        text: $systemPrompt,
                        axis: .vertical
                    )
                    .lineLimit(5...12)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .systemPrompt)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .transition(.opacity)
                    }
                }

                if existingPreset != nil {
                    Section {
                        Button("删除预设", role: .destructive, action: deletePreset)
                    }
                }
            }
            .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: errorMessage)
            .navigationTitle(existingPreset == nil ? "添加预设" : "编辑预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: savePreset)
                        .disabled(!canSave)
                }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: deleteFeedbackCount)
            .onAppear {
                if existingPreset == nil {
                    focusedField = .name
                }
            }
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func savePreset() {
        focusedField = nil
        let failure = model.savePreset(
            id: existingPreset?.id,
            name: name,
            kind: kind,
            systemPrompt: systemPrompt
        )
        if let failure {
            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                errorMessage = failure
            }
            return
        }
        dismiss()
    }

    private func deletePreset() {
        guard let existingPreset else { return }
        focusedField = nil
        if model.deletePreset(id: existingPreset.id) {
            deleteFeedbackCount += 1
            dismiss()
        } else {
            withAnimation(AppMotion.smooth(reduceMotion: reduceMotion)) {
                errorMessage = model.promptErrorMessage ?? String(localized: "删除失败，请重试")
            }
        }
    }
}

#if DEBUG
    #Preview {
        let model = LLMSettingsModel.preview()
        model.load()
        return AIPromptPresetEditorSheet(
            model: model,
            existingPreset: nil,
            initialKind: .textTransform
        )
    }
#endif
