import Foundation
import Observation

/// 图库展示偏好（排序方向与网格样式），经注入的 `UserDefaults` 持久化；传 `nil` 时只保留在内存。
/// 修改入口统一走 `GalleryModel.setSortOrder(_:)` / `setGridStyle(_:)`，由它同步重排展示列表。
@MainActor
@Observable
final class GalleryDisplayPreferences {
    private(set) var sortOrder: GallerySortOrder
    private(set) var gridStyle: GalleryGridStyle

    private let userDefaults: UserDefaults?

    static let sortOrderDefaultsKey = "gallery.sortOrder"
    static let gridStyleDefaultsKey = "gallery.gridStyle"

    init(userDefaults: UserDefaults?) {
        self.userDefaults = userDefaults
        self.sortOrder =
            userDefaults?.string(forKey: Self.sortOrderDefaultsKey).flatMap(GallerySortOrder.init(rawValue:))
            ?? .newestFirst
        self.gridStyle =
            userDefaults?.string(forKey: Self.gridStyleDefaultsKey).flatMap(GalleryGridStyle.init(rawValue:))
            ?? .square
    }

    func setSortOrder(_ order: GallerySortOrder) {
        guard sortOrder != order else { return }
        sortOrder = order
        userDefaults?.set(order.rawValue, forKey: Self.sortOrderDefaultsKey)
    }

    func setGridStyle(_ style: GalleryGridStyle) {
        guard gridStyle != style else { return }
        gridStyle = style
        userDefaults?.set(style.rawValue, forKey: Self.gridStyleDefaultsKey)
    }
}
