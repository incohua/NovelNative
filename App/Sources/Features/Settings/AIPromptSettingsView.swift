import NovelCore
import SwiftUI

/// 设置 -> AI 指令管理二级页：独立定制 4 类内置系统指令，并管理跨模型共享的文本与看图反推预设。
struct AIPromptSettingsView: View {
    private enum EditorTarget: Identifiable {
        case create(AIPromptPresetKind)
        case edit(AIPromptPreset)

        var id: String {
            switch self {
            case .create(let kind):
                return "create-\(kind.rawValue)"
            case .edit(let preset):
                return preset.id.uuidString
            }
        }
    }

    @Bindable var model: LLMSettingsModel
    @State private var activePresetEditor: EditorTarget?
    @State private var deleteFeedbackCount = 0
    @Environment(\.editMode) private var editMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var textPresets: [AIPromptPreset] {
        model.textTransformPresets
    }

    private var visionPresets: [AIPromptPreset] {
        model.img2PromptPresets
    }

    private var hasAnyPresets: Bool {
        !model.promptConfiguration.presets.isEmpty
    }

    var body: some View {
        List {
            if let errorMessage = model.promptErrorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .transition(.opacity)
                }
            }

            Section("内置指令") {
                ForEach(AIPromptScenario.allCases, id: \.self) { scenario in
                    NavigationLink {
                        AIPromptScenarioEditorView(model: model, scenario: scenario)
                    } label: {
                        LabeledContent {
                            if model.promptConfiguration.isOverridden(scenario) {
                                Text("已修改")
                                    .foregroundStyle(.secondary)
                            }
                        } label: {
                            Label(
                                AIPromptLabels.scenarioTitle(scenario),
                                systemImage: AIPromptLabels.scenarioSymbol(scenario)
                            )
                        }
                    }
                }
            }

            presetSection(
                title: "文本提示词预设",
                kind: .textTransform,
                presets: textPresets
            )

            presetSection(
                title: "看图反推预设",
                kind: .img2Prompt,
                presets: visionPresets
            )
        }
        .animation(AppMotion.smooth(reduceMotion: reduceMotion), value: model.promptErrorMessage)
        .navigationTitle("AI 指令")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasAnyPresets {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("添加预设", systemImage: AppSymbols.add) {
                    activePresetEditor = .create(.textTransform)
                }
            }
        }
        .onChange(of: hasAnyPresets) { _, hasItems in
            if !hasItems && editMode?.wrappedValue.isEditing == true {
                editMode?.wrappedValue = .inactive
            }
        }
        .onDisappear {
            model.clearPromptError()
        }
        .sheet(item: $activePresetEditor) { target in
            switch target {
            case .create(let defaultKind):
                AIPromptPresetEditorSheet(
                    model: model,
                    existingPreset: nil,
                    initialKind: defaultKind
                )
            case .edit(let preset):
                AIPromptPresetEditorSheet(
                    model: model,
                    existingPreset: preset,
                    initialKind: preset.kind
                )
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: deleteFeedbackCount)
    }

    private func presetSection(
        title: LocalizedStringKey,
        kind: AIPromptPresetKind,
        presets: [AIPromptPreset]
    ) -> some View {
        Section(title) {
            ForEach(presets) { preset in
                Button {
                    activePresetEditor = .edit(preset)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(preset.name)
                            .foregroundStyle(.primary)
                        Text(preset.systemPrompt)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .onDelete { offsets in
                deletePresets(in: presets, at: offsets)
            }
            .onMove { source, destination in
                _ = model.movePresets(kind: kind, from: source, to: destination)
            }

            Button {
                activePresetEditor = .create(kind)
            } label: {
                Label("添加预设", systemImage: AppSymbols.add)
            }
        }
    }

    private func deletePresets(in presets: [AIPromptPreset], at offsets: IndexSet) {
        let targets = offsets.compactMap { presets.indices.contains($0) ? presets[$0].id : nil }
        guard !targets.isEmpty else { return }
        var deletedAny = false
        for id in targets {
            if model.deletePreset(id: id) {
                deletedAny = true
            }
        }
        if deletedAny {
            deleteFeedbackCount += 1
        }
    }
}

#if DEBUG
    #Preview {
        let store = InMemoryAIPromptStore(
            configuration: AIPromptConfiguration(
                scenarioOverrides: [.refine: "Preserve character hair and outfit strictly."],
                presets: [
                    AIPromptPreset(
                        name: "转为厚涂油画",
                        kind: .textTransform,
                        systemPrompt: "Rewrite lighting and rendering style into painterly oil painting tags."
                    ),
                    AIPromptPreset(
                        name: "仅提取画风与光影",
                        kind: .img2Prompt,
                        systemPrompt: "Output only art style, brushwork, color palette, and lighting Danbooru tags."
                    ),
                ],
                hasMigratedLegacyProfilePrompts: true
            )
        )
        let model = LLMSettingsModel.preview(
            dependencies: .preview(aiPromptStore: store)
        )
        model.load()
        return NavigationStack {
            AIPromptSettingsView(model: model)
        }
    }
#endif
