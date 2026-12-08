import SwiftUI

/// 生成页底部提示词卡片：同一张卡片在收起（输入摘要 + 参数条）与展开（全高编辑）之间改变高度。
/// 先后顺序：展开时摘要内容先淡出、卡片长高、编辑内容最后淡入；收起时编辑内容先淡出、卡片收回、摘要内容再出现。
struct GeneratePromptSurfaceView: View {
    enum AccessibilityFocusTarget: Hashable {
        case composer
        case editor
    }

    @Bindable var model: GenerateModel
    var focus: FocusState<PromptEditorField?>.Binding
    var accessibilityFocus: AccessibilityFocusState<AccessibilityFocusTarget?>.Binding
    @Binding var composerHeight: CGFloat
    let expandedHeight: CGFloat
    let onOpenPromptEditor: (PromptSegment) -> Void
    var onTriggerMetadataImport: (MetadataImportSource) -> Void = { _ in }
    var onTriggerImg2Prompt: ((MetadataImportSource) -> Void)? = nil
    var onPasteFromClipboard: (() -> Void)? = nil
    var onRequestImg2Prompt: (() -> Void)? = nil
    let onFinish: () -> Void
    let onSend: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func composerOpacityAnimation(isEditing: Bool) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.15)
        }
        return .easeOut(duration: 0.12).delay(isEditing ? 0 : 0.2)
    }

    private var editorTransition: AnyTransition {
        if reduceMotion {
            return .opacity.animation(.easeOut(duration: 0.15))
        }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.2)),
            removal: .opacity.animation(.easeIn(duration: 0.1))
        )
    }

    var body: some View {
        let isEditing = model.isPromptEditing
        ZStack(alignment: .top) {
            GeneratePromptCardBackground()

            GenerateComposerCardView(
                model: model,
                onOpenPromptEditor: onOpenPromptEditor,
                onTriggerMetadataImport: onTriggerMetadataImport,
                onTriggerImg2Prompt: onTriggerImg2Prompt
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                composerHeight = height
            }
            .opacity(isEditing ? 0 : 1)
            .animation(composerOpacityAnimation(isEditing: isEditing), value: isEditing)
            .allowsHitTesting(!isEditing)
            .accessibilityHidden(isEditing)
            .accessibilityFocused(accessibilityFocus, equals: .composer)

            if isEditing {
                GeneratePromptEditorView(
                    model: model,
                    focus: focus,
                    onPasteFromClipboard: onPasteFromClipboard,
                    onRequestImg2Prompt: onRequestImg2Prompt,
                    onFinish: onFinish,
                    onSend: onSend
                )
                .accessibilityFocused(accessibilityFocus, equals: .editor)
                .transition(editorTransition)
            }
        }
        .frame(height: isEditing ? max(expandedHeight, composerHeight) : composerHeight, alignment: .top)
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
    }
}

#if DEBUG
    private struct GeneratePromptSurfacePreviewHost: View {
        @State private var model: GenerateModel = {
            let m = GenerateModel.preview()
            m.positivePrompt = "1girl, silver hair, neon rain"
            return m
        }()
        @FocusState private var focus: PromptEditorField?
        @AccessibilityFocusState private var accessibilityFocus: GeneratePromptSurfaceView.AccessibilityFocusTarget?
        @State private var composerHeight: CGFloat = 148

        var body: some View {
            VStack {
                Spacer()
                GeneratePromptSurfaceView(
                    model: model,
                    focus: $focus,
                    accessibilityFocus: $accessibilityFocus,
                    composerHeight: $composerHeight,
                    expandedHeight: 420,
                    onOpenPromptEditor: { _ in model.isPromptEditing = true },
                    onFinish: { model.isPromptEditing = false },
                    onSend: { model.isPromptEditing = false }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .background(Color(.systemGroupedBackground))
        }
    }

    #Preview("浅色") {
        GeneratePromptSurfacePreviewHost()
            .preferredColorScheme(.light)
    }

    #Preview("深色") {
        GeneratePromptSurfacePreviewHost()
            .preferredColorScheme(.dark)
    }
#endif
