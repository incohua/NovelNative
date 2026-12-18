/// NovelAI 提示词标签分类顺序（画师与画风 → 主体 → 角色与服饰 → 其他 → 场景与光影 → 质量修饰）。
/// 对齐官方 `tutorial-artstyles/` 建议：画师/画风词前置，质量修饰与 `Text:` 后置。
nonisolated enum PromptTagCategory: Int, Comparable, CaseIterable, Sendable {
    case style = 0
    case subject = 1
    case character = 2
    case other = 3
    case scene = 4
    case quality = 5

    static func < (lhs: PromptTagCategory, rhs: PromptTagCategory) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
