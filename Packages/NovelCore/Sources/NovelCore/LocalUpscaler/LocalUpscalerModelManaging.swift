import Foundation

/// 本地 Core ML 超分模型按需下载、校验、安装与空间管理协议。
public protocol LocalUpscalerModelManaging: Sendable {
    func spec(for id: LocalUpscalerModelID) -> LocalUpscalerModelSpec
    func status(for id: LocalUpscalerModelID) async -> LocalUpscalerModelStatus
    func allStatuses() async -> [LocalUpscalerModelID: LocalUpscalerModelStatus]
    func installedPackageURL(for id: LocalUpscalerModelID) async -> URL?

    @discardableResult
    func install(
        _ id: LocalUpscalerModelID,
        onProgress: (@Sendable (LocalUpscalerModelStatus) -> Void)?
    ) async throws(LocalUpscalerModelError) -> LocalUpscalerModelStatus

    func cancelDownload(for id: LocalUpscalerModelID) async
    func remove(_ id: LocalUpscalerModelID) async throws
    func removeAll() async throws
    func totalInstalledBytes() async -> Int64
}
