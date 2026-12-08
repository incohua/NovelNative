import NovelCore

extension GenerateModel {
    /// 切换当前提示词分段中第 `index` 个词条的临时禁用状态（`/*...*/`）。
    func toggleActivePromptTagDisabled(at index: Int) {
        guard let updated = PromptTagEditor.togglingDisabled(activePromptText, tokenAt: index) else {
            return
        }
        activePromptText = updated
    }

    /// 拖拽重排当前提示词分段中的词条顺序，保留各自权重与临时禁用包裹。
    func moveActivePromptTag(from fromIndex: Int, to toIndex: Int) {
        guard
            let updated = PromptTagEditor.moving(activePromptText, tokenAt: fromIndex, to: toIndex),
            updated != activePromptText
        else {
            return
        }
        activePromptText = updated
    }
}
