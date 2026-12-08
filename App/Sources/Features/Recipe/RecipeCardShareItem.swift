import CoreTransferable
import Foundation
import NovelCore
import UniformTypeIdentifiers

/// 供 `ShareLink` 懒渲染并导出 PNG 配方分享卡的 `Transferable` 包装；
/// 显式 `nonisolated` 避免系统分享后台队列触发 SE-0423 主线程断言。
nonisolated struct RecipeCardShareItem: Transferable, Sendable {
    let preset: StylePreset
    let galleryImageFiles: any GalleryImageFileStore
    let recipeImageFiles: any GalleryImageFileStore

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { item in
            let url = try await writeTemporaryExportFile(for: item)
            return SentTransferredFile(url)
        }
    }

    @concurrent
    static func writeTemporaryExportFile(for item: RecipeCardShareItem) async throws -> URL {
        let pngData = try await RecipeShareCardRenderer.buildRecipeCardPNG(
            for: item.preset,
            galleryImageFiles: item.galleryImageFiles,
            recipeImageFiles: item.recipeImageFiles
        )
        let exportRootDirectory = URL.temporaryDirectory.appending(
            path: "NovelNativeShareExports",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: exportRootDirectory, withIntermediateDirectories: true)
        cleanupExpiredExports(in: exportRootDirectory)

        let itemDirectory = exportRootDirectory.appending(
            path: item.preset.id.uuidString,
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: itemDirectory, withIntermediateDirectories: true)

        let baseName = sanitizedFileName(from: item.preset.name, fallback: "Recipe")
        let url = itemDirectory.appending(
            path: "\(baseName).png",
            directoryHint: .notDirectory
        )
        try pngData.write(to: url, options: .atomic)
        return url
    }

    private static func sanitizedFileName(from raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidChars = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = trimmed.components(separatedBy: invalidChars).joined(separator: "-")
        let limited = String(cleaned.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines)
        return limited.isEmpty ? "\(fallback)-\(UUID().uuidString.prefix(6))" : limited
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
