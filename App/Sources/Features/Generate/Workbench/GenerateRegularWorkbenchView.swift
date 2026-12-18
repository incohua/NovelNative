import NovelCore
import SwiftUI

/// iPad Regular 宽右侧常驻工作台面板枚举。
enum GenerateWorkbenchPanel: Hashable {
    case prompt
    case parameters
    case stylePresets
}

/// iPad Regular 宽右侧原生 `.inspector` 工作台视图：
/// 将「提示词 / 参数 / 配方」三面板切换、上下文重置/新建触发器与底部附件条/控制栏从 `GenerateView` 解耦。
struct GenerateRegularWorkbenchView: View {
    @Bindable var model: GenerateModel
    @Binding var activePanel: GenerateWorkbenchPanel
    @Binding var parametersFocusSeedTrigger: UUID?
    @Binding var parametersScrollCustomTrigger: UUID?
    @Binding var focus: PromptEditorField?
    let onTriggerMetadataImport: (MetadataImportSource) -> Void
    var onTriggerImg2Prompt: ((MetadataImportSource) -> Void)? = nil
    let onPasteFromClipboard: () -> Void
    var onRequestImg2Prompt: (() -> Void)? = nil
    let onOpenWorkbenchPanel: (GenerateWorkbenchPanel) -> Void
    let onOpenSeedEditor: () -> Void
    let onOpenCustomResolution: () -> Void
    let onPrepareForGeneration: () -> Void
    let onTriggerGeneration: () -> Void

    @State private var parametersResetTrigger: UUID?
    @State private var stylePresetCreateTrigger: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var subtleControlAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2)
    }

    private var showsRegularKeyboardAccessory: Bool {
        focus != nil && (model.promptEditorMode == .text || focus == .draft)
    }

    private var canTriggerRegularGeneration: Bool {
        let hasPendingPositiveDraft =
            model.activePromptSegment == .positive
            && !model.tagDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return model.canStartGeneration || hasPendingPositiveDraft
    }

    var body: some View {
        NavigationStack {
            Group {
                switch activePanel {
                case .prompt:
                    regularPromptPanel
                        .transition(.opacity)
                case .parameters:
                    GenerateParametersSheet(
                        model: model,
                        presentationMode: .embedded,
                        focusSeedTrigger: $parametersFocusSeedTrigger,
                        scrollCustomTrigger: $parametersScrollCustomTrigger,
                        resetTrigger: $parametersResetTrigger
                    )
                    .transition(.opacity)
                case .stylePresets:
                    StylePresetPickerSheet(
                        model: model,
                        presentationMode: .embedded,
                        createPresetTrigger: $stylePresetCreateTrigger
                    )
                    .transition(.opacity)
                }
            }
            .animation(AppMotion.smooth(reduceMotion: reduceMotion, duration: 0.2), value: activePanel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("编辑面板", selection: $activePanel) {
                        Text("提示词").tag(GenerateWorkbenchPanel.prompt)
                        Text("参数").tag(GenerateWorkbenchPanel.parameters)
                        Text("配方").tag(GenerateWorkbenchPanel.stylePresets)
                    }
                    .pickerStyle(.segmented)
                    .frame(minWidth: 168, idealWidth: 196, maxWidth: 210)
                    .accessibilityIdentifier(AccessibilityID.Generate.workbenchPanelPicker)
                }

                if activePanel == .parameters {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("重置") {
                            parametersResetTrigger = UUID()
                        }
                    }
                } else if activePanel == .stylePresets {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("新建配方", systemImage: AppSymbols.add) {
                            stylePresetCreateTrigger = UUID()
                        }
                        .labelStyle(.iconOnly)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // 统一单层底部安全区：iPad 弹出软键盘联想条时无缝替换为联想条，避免两层 safeAreaInset 叠加挤压编辑区
                Group {
                    if activePanel == .prompt && showsRegularKeyboardAccessory {
                        GenerateKeyboardAccessoryView(
                            model: model,
                            maxExpandedHeight: 180
                        )
                        .background {
                            Button("开始生成", action: onTriggerGeneration)
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(!canTriggerRegularGeneration)
                                .frame(width: 0, height: 0)
                                .opacity(0)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .transition(.opacity)
                    } else {
                        VStack(spacing: 8) {
                            if model.hasAnyFloatingAttachment {
                                GenerateAttachmentRailView(
                                    model: model,
                                    horizontalPadding: 12,
                                    onOpenStylePresets: { onOpenWorkbenchPanel(.stylePresets) },
                                    onOpenParameters: { onOpenWorkbenchPanel(.parameters) },
                                    onOpenSeedEditor: onOpenSeedEditor
                                )
                                .transition(.opacity)
                            }

                            GenerateControlBarView(
                                model: model,
                                showsPanelShortcuts: false,
                                onTriggerMetadataImport: onTriggerMetadataImport,
                                onTriggerImg2Prompt: onTriggerImg2Prompt,
                                onOpenStylePresets: { onOpenWorkbenchPanel(.stylePresets) },
                                onOpenParameters: { onOpenWorkbenchPanel(.parameters) },
                                onOpenCustomResolution: onOpenCustomResolution,
                                onBeforeGenerate: onPrepareForGeneration
                            )
                            .padding(.horizontal, 12)
                        }
                        .padding(.top, model.hasAnyFloatingAttachment ? 8 : 10)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity)
                        .background(Color(.systemGroupedBackground))
                        .overlay(alignment: .top) {
                            if activePanel != .prompt {
                                Divider()
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .animation(subtleControlAnimation, value: model.hasAnyFloatingAttachment)
                .animation(subtleControlAnimation, value: showsRegularKeyboardAccessory)
            }
        }
    }

    private var regularPromptPanel: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                GeneratePromptModeControls(model: model)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                Divider()

                GeneratePromptEditorView(
                    model: model,
                    focus: $focus,
                    showsTrailingSubmitButton: false,
                    autoFocusOnAppear: false,
                    onPasteFromClipboard: onPasteFromClipboard,
                    onRequestImg2Prompt: onRequestImg2Prompt,
                    onFinish: { focus = nil },
                    onSend: onTriggerGeneration
                )
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 18, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

#if DEBUG
    private struct GenerateRegularWorkbenchPreviewHost: View {
        @State private var model = GenerateModel.preview()
        @State private var activePanel: GenerateWorkbenchPanel = .prompt
        @State private var seedTrigger: UUID?
        @State private var customTrigger: UUID?
        @State private var focus: PromptEditorField?

        var body: some View {
            GenerateRegularWorkbenchView(
                model: model,
                activePanel: $activePanel,
                parametersFocusSeedTrigger: $seedTrigger,
                parametersScrollCustomTrigger: $customTrigger,
                focus: $focus,
                onTriggerMetadataImport: { _ in },
                onPasteFromClipboard: {},
                onOpenWorkbenchPanel: { activePanel = $0 },
                onOpenSeedEditor: {},
                onOpenCustomResolution: {},
                onPrepareForGeneration: {},
                onTriggerGeneration: {}
            )
            .frame(width: 360)
        }
    }

    #Preview("浅色") {
        GenerateRegularWorkbenchPreviewHost()
            .preferredColorScheme(.light)
    }

    #Preview("深色") {
        GenerateRegularWorkbenchPreviewHost()
            .preferredColorScheme(.dark)
    }
#endif
