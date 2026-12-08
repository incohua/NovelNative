/// 生成页「先选图、后智能分流」的触发来源（相册选图或文件导入）。
enum MetadataImportSource: Hashable {
    case photoLibrary
    case files
}
