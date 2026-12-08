/// 图库标签汇总项（含全局作品引用计数与当前目标作品集合的三态状态）。
struct GalleryTagSummary: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let totalCount: Int
    let selectionState: GalleryTagSelectionState
}
