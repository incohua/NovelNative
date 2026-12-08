import Foundation

/// 图库顶栏快捷筛选条件。
enum GalleryFilter: Hashable, CaseIterable {
    case all
    case favorites

    var title: String {
        switch self {
        case .all:
            return String(localized: "全部")
        case .favorites:
            return String(localized: "收藏")
        }
    }
}
