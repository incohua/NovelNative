import Foundation

/// 解压出来的单个 ZIP 文件条目。
public struct ZipArchiveEntry: Equatable, Sendable {
    /// 归档内的相对路径。
    public var filename: String
    /// 解压后的文件原始字节。
    public var data: Data

    public init(filename: String, data: Data) {
        self.filename = filename
        self.data = data
    }
}
