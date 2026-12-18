import Foundation

/// 图库当前按画风配方索引筛选或展示详情归属时使用的轻量值类型。
nonisolated struct GalleryRecipeFilter: Equatable, Hashable, Sendable {
    let id: UUID
    let name: String
}
