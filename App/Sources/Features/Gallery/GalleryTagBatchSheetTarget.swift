import Foundation

/// 驱动单张或多选批量标签编辑面板的目标作品集合。
struct GalleryTagBatchSheetTarget: Identifiable, Equatable {
    let id = UUID()
    let recordIDs: Set<UUID>
}
