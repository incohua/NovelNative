import Foundation

/// 按需下载共现预测数据包的管理协议（支持状态查询、进度回调、取消、热挂载与卸载）。
public protocol CooccurrenceDataPackManaging: Sendable {
    /// 压缩包预计下载字节数（供设置页展示）。
    var archiveSizeBytes: Int64 { get }

    /// 获取当前安装或下载状态。
    func currentStatus() async -> CooccurrenceDataPackStatus

    /// 获取当前已就绪的共现预测查询仓库；未安装时返回 `nil`。
    func activeRepository() async -> (any CooccurrenceQuerying)?

    /// 按需下载、校验、流式解压并热挂载共现预测数据包。
    @discardableResult
    func install(
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)?
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus

    /// 取消正在进行的下载任务并清理临时文件。
    func cancelDownload() async

    /// 卸载本地共现预测数据包并释放磁盘空间。
    func uninstall() async throws
}
