import NovelCore
import SwiftUI

/// 自定义参数预设管理页：通过 `NavigationStack` 推入展示，支持点击套用、独立编辑页新建与修改（含平台默认质量词与负面词预设）、覆盖更新、拖拽调序与删除。
struct GenerationParameterPresetManagerView: View {
    private enum EditorTarget: Identifiable {
        case create
        case edit(GenerationParameterPreset)

        var id: String {
            switch self {
            case .create:
                "create"
            case .edit(let preset):
                preset.id.uuidString
            }
        }
    }

    @Bindable var model: GenerateModel
    var onAppliedPreset: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editMode: EditMode = .inactive
    @State private var editorTarget: EditorTarget?
    @State private var selectionFeedbackCount = 0
    @State private var reorderFeedbackCount = 0

    private var listAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.22)
    }

    var body: some View {
        Group {
            if model.parameterPresets.isEmpty {
                ContentUnavailableView {
                    Label("暂无参数预设", systemImage: AppSymbols.parameterPreset)
                } actions: {
                    Button("新建预设") {
                        editorTarget = .create
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    Section {
                        ForEach(model.parameterPresets) { preset in
                            presetRow(preset)
                        }
                        .onMove(perform: movePresets)
                    }
                }
                .environment(\.editMode, $editMode)
            }
        }
        .navigationTitle("参数预设")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: selectionFeedbackCount)
        .sensoryFeedback(.selection, trigger: reorderFeedbackCount)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !model.parameterPresets.isEmpty {
                    Button(editMode.isEditing ? "完成" : "排序") {
                        withAnimation(listAnimation) {
                            editMode = editMode.isEditing ? .inactive : .active
                        }
                    }
                }

                Button("新建预设", systemImage: AppSymbols.add) {
                    editorTarget = .create
                }
                .labelStyle(.iconOnly)
            }
        }
        .sheet(item: $editorTarget) { target in
            switch target {
            case .create:
                GenerationParameterPresetEditorView(
                    preset: nil,
                    initialSnapshot: model.currentParameterSnapshot,
                    onSave: { id, name, parameters in
                        withAnimation(listAnimation) {
                            _ = model.saveParameterPreset(
                                id: id,
                                name: name,
                                parameters: parameters,
                                applyImmediately: true
                            )
                        }
                    }
                )
            case .edit(let preset):
                let wasMatched = model.matchingParameterPresetID == preset.id
                GenerationParameterPresetEditorView(
                    preset: preset,
                    initialSnapshot: preset.parameters,
                    currentWorkbenchSnapshot: model.currentParameterSnapshot,
                    onSave: { id, name, parameters in
                        withAnimation(listAnimation) {
                            _ = model.saveParameterPreset(
                                id: id,
                                name: name,
                                parameters: parameters,
                                applyImmediately: wasMatched
                            )
                        }
                    },
                    onDelete: { id in
                        withAnimation(listAnimation) {
                            model.deleteParameterPreset(id: id)
                        }
                    }
                )
            }
        }
    }

    private func presetRow(_ preset: GenerationParameterPreset) -> some View {
        let isMatching = model.matchingParameterPresetID == preset.id
        return HStack(spacing: 12) {
            Button {
                applyPreset(preset)
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(preset.name)
                            .font(.body.weight(isMatching ? .semibold : .regular))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)

                        Text(preset.parameters.summaryText)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(Color(.secondaryLabel))
                            .lineLimit(1)

                        Text(preset.parameters.platformDefaultsSummaryText)
                            .font(.caption2)
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if isMatching {
                        Image(systemName: AppSymbols.copied)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.tint)
                            .accessibilityLabel("当前已匹配")
                    }
                }
                .padding(.vertical, 2)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if !editMode.isEditing {
                Button("编辑 \(preset.name)", systemImage: AppSymbols.edit) {
                    editorTarget = .edit(preset)
                }
                .labelStyle(.iconOnly)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: 36, height: 36)
                .contentShape(Circle().inset(by: -4))
                .buttonStyle(.borderless)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                withAnimation(listAnimation) {
                    model.deleteParameterPreset(id: preset.id)
                }
            }
            Button("编辑", systemImage: AppSymbols.edit) {
                editorTarget = .edit(preset)
            }
            .tint(.accentColor)
            Button("覆盖更新", systemImage: AppSymbols.refresh) {
                withAnimation(listAnimation) {
                    _ = model.overwriteParameterPresetWithCurrentParameters(id: preset.id)
                }
            }
            .tint(.indigo)
        }
        .contextMenu {
            Button("套用预设", systemImage: AppSymbols.copied) {
                applyPreset(preset)
            }
            Button("编辑预设…", systemImage: AppSymbols.edit) {
                editorTarget = .edit(preset)
            }
            Button("用当前参数更新", systemImage: AppSymbols.refresh) {
                withAnimation(listAnimation) {
                    _ = model.overwriteParameterPresetWithCurrentParameters(id: preset.id)
                }
            }
            Divider()
            Button("删除", systemImage: AppSymbols.delete, role: .destructive) {
                withAnimation(listAnimation) {
                    model.deleteParameterPreset(id: preset.id)
                }
            }
        }
    }

    private func applyPreset(_ preset: GenerationParameterPreset) {
        selectionFeedbackCount += 1
        withAnimation(listAnimation) {
            _ = model.applyParameterPreset(id: preset.id)
        }
        if let onAppliedPreset {
            onAppliedPreset()
        } else {
            dismiss()
        }
    }

    private func movePresets(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        reorderFeedbackCount += 1
        model.moveParameterPresets(fromOffsets: offsets, toOffset: destination)
    }
}

#if DEBUG
    #Preview {
        let model = GenerateModel.preview()
        _ = model.saveCurrentParametersAsPreset(name: "23 步速出")
        return NavigationStack {
            GenerationParameterPresetManagerView(model: model)
        }
    }
#endif
