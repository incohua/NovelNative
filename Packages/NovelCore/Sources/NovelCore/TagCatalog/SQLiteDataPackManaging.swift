import Foundation

/// 按需下载 SQLite 词库数据包的管理协议（支持完整词库与完整中文词典的下载、校验、热挂载与卸载）。
public protocol SQLiteDataPackManaging: Sendable {
    /// 数据包预计下载字节数。
    var archiveSizeBytes: Int64 { get }

    /// 获取当前安装或下载状态。
    func currentStatus() async -> CooccurrenceDataPackStatus

    /// 获取当前已校验可用的本地 SQLite 文件路径；未安装时返回 `nil`。
    func activeDatabaseURL() async -> URL?

    /// 按需下载、校验并原子安装 SQLite 词库数据包。
    @discardableResult
    func install(
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)?
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus

    /// 取消正在进行的下载任务并清理临时文件。
    func cancelDownload() async

    /// 卸载本地 SQLite 词库数据包并释放磁盘空间。
    func uninstall() async throws
}
