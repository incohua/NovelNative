import Foundation

/// 解析 ZIP 归档时可能发生的格式与安全错误。
public enum ZipArchiveError: Error, Equatable, Sendable {
    /// 不是有效的 ZIP 文件（缺少 EOCD 或文件头签名）。
    case invalidArchive
    /// 中央目录或条目的偏移与长度越界。
    case corruptedEntry
    /// 文件名包含非法路径穿越或无法解码为 UTF-8。
    case unsafeEntryPath
    /// 遇到不支持的 ZIP 压缩方式（仅支持 Stored 0 与 Deflate 8）。
    case unsupportedCompressionMethod(UInt16)
    /// 单条目或总解压体积超出安全上限。
    case entryTooLarge
    /// Deflate 解压失败或解压后长度与声明不符。
    case decompressionFailed
}
