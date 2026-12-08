/// NovelAI 提示词标签分类顺序（主体 → 角色与服饰 → 其他 → 场景与光影 → 画师与画风 → 质量修饰）。
nonisolated enum PromptTagCategory: Int, Comparable, CaseIterable, Sendable {
    case subject = 0
    case character = 1
    case other = 2
    case scene = 3
    case style = 4
    case quality = 5

    static func < (lhs: PromptTagCategory, rhs: PromptTagCategory) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
