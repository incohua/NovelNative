import Foundation

/// 图库网格的时间排序方向。
enum GallerySortOrder: String, CaseIterable, Hashable, Sendable {
    case newestFirst
    case oldestFirst

    var title: String {
        switch self {
        case .newestFirst: String(localized: "最新在前")
        case .oldestFirst: String(localized: "最早在前")
        }
    }

    var symbolName: String {
        switch self {
        case .newestFirst: AppSymbols.sortNewestFirst
        case .oldestFirst: AppSymbols.sortOldestFirst
        }
    }
}
