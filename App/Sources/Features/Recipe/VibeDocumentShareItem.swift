import CoreTransferable
import Foundation
import NovelCore
import UniformTypeIdentifiers

/// 供 `ShareLink` 懒导出官方 `.naiv4vibe` / `.naiv4vibebundle` 文件的 `Transferable` 包装；
/// 显式 `nonisolated` 避免系统分享后台队列触发 SE-0423 主线程断言。
nonisolated struct VibeDocumentShareItem: Transferable, Sendable {
    private enum Source: Sendable {
        case memoryFiles([VibeTransferFile], suggestedName: String)
        case manualVibeItems([VibeSourceItem], suggestedName: String)
        case recipe(StylePreset, recipeImageFiles: any GalleryImageFileStore)
    }

    private let source: Source

    init(files: [VibeTransferFile], suggestedName: String = "NovelNative-Vibe") {
        self.source = .memoryFiles(files, suggestedName: suggestedName)
    }

    /// 懒导出手动参考图中的预编码 Vibe（仅在触发分享时在后台装配，避免在 SwiftUI `body` 滑杆拖动热路径重复构造）。
    init(manualItems: [VibeSourceItem], suggestedName: String = "NovelNative-Vibe") {
        self.source = .manualVibeItems(manualItems, suggestedName: suggestedName)
    }

    init(preset: StylePreset, recipeImageFiles: any GalleryImageFileStore) {
        self.source = .recipe(preset, recipeImageFiles: recipeImageFiles)
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            let url = try await writeTemporaryExportFile(for: item)
            return SentTransferredFile(url)
        }
    }

    @concurrent
    static func writeTemporaryExportFile(for item: VibeDocumentShareItem) async throws -> URL {
        let files: [VibeTransferFile]
        let suggestedName: String
        switch item.source {
        case .memoryFiles(let providedFiles, let name):
            files = providedFiles
            suggestedName = name
        case .manualVibeItems(let manualItems, let name):
            files = manualItems.compactMap { entry in
                guard var file = entry.preencodedFile else { return nil }
                if let stripped = file.strippedToEncodingOnly(thumbnailData: entry.previewImageData) {
                    file = stripped
                }
                if file.name == nil {
                    file.name = entry.displayName
                }
                var info = file.importInfo ?? VibeTransferFile.ImportInfo()
                info.strength = entry.strength
                info.informationExtracted = entry.informationExtracted
                file.importInfo = info
                return file
            }
            suggestedName = name
        case .recipe(let preset, let store):
            files = await RecipeShareCardRenderer.loadExportableVibeFiles(
                for: preset,
                recipeImageFiles: store
            )
            suggestedName = preset.name
        }

        let document = try VibeTransferDocument.makeExportDocument(from: files)
        let data = try document.encode(prettyPrinted: false)

        let exportDirectory = URL.temporaryDirectory.appending(
            path: "NovelNativeShareExports",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        cleanupExpiredExports(in: exportDirectory)

        let baseName = sanitizedFileName(from: suggestedName, fallback: "NovelNative-Vibe")
        let url = exportDirectory.appending(
            path: "\(baseName).\(document.fileExtension)",
            directoryHint: .notDirectory
        )
        try data.write(to: url, options: .atomic)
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
