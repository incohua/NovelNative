import NovelCore
import SwiftUI

/// 生成页提示词标签视图适配器：直接复用 `PromptTagListView` 并绑定到 `GenerateModel` 当前分段。
struct GeneratePromptTagListView: View {
    @Bindable var model: GenerateModel
    let placeholder: String

    var body: some View {
        PromptTagListView(
            prompt: model.activePromptText,
            placeholder: placeholder,
            weightStyle: model.promptWeightStyle,
            tagCatalog: model.tagCatalog,
            onUpdateTag: { index, newText in
                model.replaceActivePromptTagText(at: index, with: newText)
            },
            onAdjustWeight: { index, step in
                model.adjustActivePromptTag(at: index, step: step)
            },
            onResetWeight: { index in
                model.resetActivePromptTagWeight(at: index)
            },
            onToggleDisabled: { index in
                model.toggleActivePromptTagDisabled(at: index)
            },
            onRemoveTag: { index in
                model.removeActivePromptTag(at: index)
            },
            onMoveTag: { fromIndex, toIndex in
                model.moveActivePromptTag(from: fromIndex, to: toIndex)
            }
        )
    }
}

#if DEBUG
    #Preview {
        let model = GenerateModel.preview()
        model.positivePrompt = "1girl, 1.2::silver hair::, serafuku"
        return GeneratePromptTagListView(model: model, placeholder: "输入画面描述或中文标签…")
            .padding()
    }
#endif
