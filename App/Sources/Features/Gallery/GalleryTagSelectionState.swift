/// 多选作品下的标签三态归属（对齐 Pixcall 交集/半选/未选非破坏性批量打标）。
enum GalleryTagSelectionState: Equatable, Sendable {
    case none
    case partial
    case all
}
