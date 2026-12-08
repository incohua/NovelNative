import Foundation

/// 图库网格的单元格样式：等宽方形或按图片原始宽高比排布。
enum GalleryGridStyle: String, CaseIterable, Hashable, Sendable {
    case square
    case aspect

    var title: String {
        switch self {
        case .square: String(localized: "方形网格")
        case .aspect: String(localized: "原比例网格")
        }
    }

    var symbolName: String {
        switch self {
        case .square: AppSymbols.gridSquare
        case .aspect: AppSymbols.gridAspect
        }
    }
}
