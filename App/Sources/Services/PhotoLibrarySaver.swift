import Foundation
import NovelCore
import Photos

/// 使用 Photos 框架无损写入 PNG / WebP 原图字节或文件（保留图像内嵌生成元数据）。
/// 必须显式 `nonisolated`：`PHPhotoLibrary.performChanges` 在后台串行队列执行闭包，
/// 若继承 App 默认 `MainActor` 隔离会触发编译器注入的主线程队列断言崩溃。
nonisolated enum PhotoLibrarySaver {
    enum SaveError: Error, Sendable {
        case unauthorized
        case saveFailed
    }

    @concurrent
    static func saveImageData(_ data: Data) async throws(SaveError) {
        try await ensureAuthorization()
        do {
            try await PHPhotoLibrary.shared().performChanges(makeAssetCreationBlock(for: data))
        } catch {
            Log.storage.error("保存图片至系统相册失败: \(String(describing: error))")
            throw .saveFailed
        }
    }

    /// 批量直接从本地文件 URL 零拷贝写入系统相册，单次 `performChanges` 提交，避免主线程整文件读盘。
    @concurrent
    static func saveImageFileURLs(_ urls: [URL]) async throws(SaveError) {
        guard !urls.isEmpty else { return }
        try await ensureAuthorization()
        do {
            try await PHPhotoLibrary.shared().performChanges(makeBatchFileAssetCreationBlock(for: urls))
        } catch {
            Log.storage.error("批量保存图库文件至系统相册失败: \(String(describing: error))")
            throw .saveFailed
        }
    }

    private static func ensureAuthorization() async throws(SaveError) {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw .unauthorized
        }
    }

    static func makeAssetCreationBlock(for data: Data) -> @Sendable () -> Void {
        {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }

    static func makeBatchFileAssetCreationBlock(for urls: [URL]) -> @Sendable () -> Void {
        {
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            for url in urls {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: url, options: options)
            }
        }
    }
}
