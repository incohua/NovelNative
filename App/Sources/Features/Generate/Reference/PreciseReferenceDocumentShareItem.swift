import CoreTransferable
import Foundation
import NovelCore
import UniformTypeIdentifiers

/// 供 `ShareLink` 懒导出官方 `reference_images.zip` 的 `Transferable` 包装；
/// 显式 `nonisolated` 避免系统分享后台队列触发 SE-0423 主线程断言。
nonisolated struct PreciseReferenceDocumentShareItem: Transferable, Sendable {
    private let entries: [PreciseReferenceEntry]

    init(entries: [PreciseReferenceEntry]) {
        self.entries = entries
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .zip) { item in
            let url = try await writeTemporaryExportFile(for: item)
            return SentTransferredFile(url)
        }
    }

    @concurrent
    static func writeTemporaryExportFile(for item: PreciseReferenceDocumentShareItem) async throws -> URL {
        let document = PreciseReferenceDocument(entries: item.entries)
        let data = try document.encode()

        let exportDirectory = URL.temporaryDirectory.appending(
            path: "NovelNativeShareExports",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)

        let url = exportDirectory.appending(
            path: PreciseReferenceDocument.defaultArchiveFilename,
            directoryHint: .notDirectory
        )
        try data.write(to: url, options: .atomic)
        return url
    }
}
