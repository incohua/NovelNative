import NovelCore
import SwiftUI

/// 生成页 Compact 底部折叠输入卡片：展示 1–2 行提示词摘要入口，并直接组合唯一共享的 `GenerateControlBarView`。
struct GenerateComposerCardView: View {
    @Bindable var model: GenerateModel
    let onOpenPromptEditor: (PromptSegment) -> Void
    var onTriggerMetadataImport: (MetadataImportSource) -> Void = { _ in }
    var onTriggerImg2Prompt: ((MetadataImportSource) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            promptTriggerRow
            GenerateControlBarView(
                model: model,
                enableGenerateShortcut: !model.isPromptEditing,
                onTriggerMetadataImport: onTriggerMetadataImport,
                onTriggerImg2Prompt: onTriggerImg2Prompt
            )
        }
        .padding(10)
    }

    private var promptTriggerRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                onOpenPromptEditor(.positive)
            } label: {
                Text(
                    model.isPositivePromptNonEmpty
                        ? model.positivePrompt
                        : String(localized: "描述画面…")
                )
                .font(.body)
                .foregroundStyle(model.isPositivePromptNonEmpty ? Color.primary : Color(.placeholderText))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("编辑正向提示词")
            .accessibilityValue(model.positivePrompt)
            .accessibilityIdentifier(AccessibilityID.Generate.positivePromptButton)

            if model.isNegativePromptNonEmpty {
                Button {
                    onOpenPromptEditor(.negative)
                } label: {
                    Text("负向")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(.tertiarySystemFill), in: .capsule)
                        .contentShape(Rectangle().inset(by: -10))
                }
                .buttonStyle(AppPressButtonStyle.pill)
                .accessibilityLabel("编辑负向提示词")
                .accessibilityIdentifier(AccessibilityID.Generate.negativePromptButton)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
    }
}

#if DEBUG
    #Preview {
        let model = GenerateModel.preview()
        model.positivePrompt = "1girl, silver hair, rain-soaked street, neon signs, cinematic lighting"
        return GenerateComposerCardView(model: model, onOpenPromptEditor: { _ in })
            .padding(10)
            .background(Color(.systemGroupedBackground))
    }
#endif
