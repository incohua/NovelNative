import Foundation

/// 配方列表排序方式。
enum RecipeSortOrder: String, CaseIterable, Hashable, Sendable {
    case custom
    case newestFirst
    case oldestFirst

    var title: String {
        switch self {
        case .custom:
            String(localized: "自定义顺序")
        case .newestFirst:
            String(localized: "最新创建")
        case .oldestFirst:
            String(localized: "最早创建")
        }
    }

    var symbolName: String {
        switch self {
        case .custom:
            AppSymbols.sortCustom
        case .newestFirst:
            AppSymbols.sortNewestFirst
        case .oldestFirst:
            AppSymbols.sortOldestFirst
        }
    }
}
