import CoreTransferable
import Foundation
import NovelCore
import UniformTypeIdentifiers

/// 供 `ShareLink` 导出 PNG / WebP / JPEG 原图字节的 `Transferable` 包装。
/// 支持内存字节或图库延迟按需读盘（多选勾选时不把原图一次性读入内存），
/// 且显式 `nonisolated` 以便系统分享面板在后台线程导出临时文件而不回跳主线程。
nonisolated struct GeneratedImageShareItem: Transferable, Equatable, Sendable {
    private enum Payload: Sendable {
        case memory(Data)
        case galleryFile(store: any GalleryImageFileStore, fileName: String)
    }

    private let payload: Payload
    let format: ImageOutputFormat

    init(image: GeneratedImage, fallbackFormat: ImageOutputFormat = .png) {
        self.payload = .memory(image.data)
        self.format = image.format ?? fallbackFormat
    }

    init(data: Data, format: ImageOutputFormat = .png) {
        self.payload = .memory(data)
        self.format = format
    }

    init(imageFiles: any GalleryImageFileStore, fileName: String, format: ImageOutputFormat) {
        self.payload = .galleryFile(store: imageFiles, fileName: fileName)
        self.format = format
    }

    static func == (lhs: GeneratedImageShareItem, rhs: GeneratedImageShareItem) -> Bool {
        guard lhs.format == rhs.format else { return false }
        switch (lhs.payload, rhs.payload) {
        case (.memory(let lData), .memory(let rData)):
            return lData == rData
        case (.galleryFile(_, let lName), .galleryFile(_, let rName)):
            return lName == rName
        default:
            return false
        }
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .image) { item in
            let url = try await writeTemporaryExportFile(for: item)
            return SentTransferredFile(url)
        }
    }

    @concurrent
    static func writeTemporaryExportFile(for item: GeneratedImageShareItem) async throws -> URL {
        let exportDirectory = URL.temporaryDirectory.appending(
            path: "NovelNativeShareExports",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        cleanupExpiredExports(in: exportDirectory)

        let ext: String
        switch item.format {
        case .webp:
            ext = "webp"
        case .jpeg:
            ext = "jpg"
        case .png:
            ext = "png"
        }

        let url = exportDirectory.appending(
            path: "NovelNative-\(UUID().uuidString).\(ext)",
            directoryHint: .notDirectory
        )

        switch item.payload {
        case .memory(let data):
            try data.write(to: url, options: .atomic)
        case .galleryFile(let store, let fileName):
            if let sourceURL = store.imageFileURL(fileName: fileName) {
                try FileManager.default.copyItem(at: sourceURL, to: url)
            } else {
                let data = try store.loadImageData(fileName: fileName)
                try data.write(to: url, options: .atomic)
            }
        }
        return url
    }

    private static func cleanupExpiredExports(in directory: URL) {
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return
        }
        let cutoff = Date.now.addingTimeInterval(-3_600)
        for url in urls {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            if let modified, modified < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
