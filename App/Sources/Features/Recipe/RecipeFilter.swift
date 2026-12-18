import Foundation

/// 配方顶栏快捷筛选条件。
enum RecipeFilter: String, Hashable, CaseIterable, Sendable {
    case all
    case favorites
    case withVibe
    case archived

    var title: String {
        switch self {
        case .all:
            String(localized: "全部")
        case .favorites:
            String(localized: "收藏")
        case .withVibe:
            String(localized: "含参考图")
        case .archived:
            String(localized: "已归档")
        }
    }
}
