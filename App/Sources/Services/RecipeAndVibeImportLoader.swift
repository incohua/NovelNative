import Foundation
import NovelCore
import UIKit
import UniformTypeIdentifiers

/// 跨配方页、参考图面板与 `.onOpenURL` 复用的统一安全导入器：
/// 自动识别 PNG 配方分享卡、官方 `.naiv4vibe`/`.naiv4vibebundle` 与 NovelAI 原图元数据。
nonisolated enum RecipeAndVibeImportLoader {
    enum ImportResult: Equatable, Sendable {
        case recipeCard(RecipeCardPayload)
        case vibeDocument(VibeTransferDocument, suggestedName: String?)
        case imageMetadata(NovelImageMetadata, previewData: Data?)
    }

    enum ImportError: Error, Equatable, Sendable {
        case unreadableFile
        case vibeError(VibeTransferError)
        case metadataError(NovelImageMetadataError)
    }

    /// 供「配方」页与 `.onOpenURL` 使用的统一导入解析（按 PNG 配方卡 → 官方 Vibe JSON → 原图元数据顺序尝试）。
    @concurrent
    static func loadForRecipeTab(
        from rawData: Data,
        suggestedName: String? = nil
    ) async throws(ImportError) -> ImportResult {
        guard !rawData.isEmpty else {
            throw .vibeError(.emptyData)
        }

        // 1. 优先识别 PNG 配方分享卡（零像素解码扫描 iTXt 块）
        do throws(VibeTransferError) {
            let payload = try RecipePNGCardCodec.extract(fromPNG: rawData)
            return .recipeCard(payload)
        } catch .invalidPNGData, .recipeChunkNotFound {
            // 非 PNG 或普通 PNG（不含配方块），继续后续通道
        } catch {
            throw .vibeError(error)
        }

        // 2. 尝试解析官方 `.naiv4vibe` / `.naiv4vibebundle` JSON
        if looksLikeJSONObject(rawData) {
            do throws(VibeTransferError) {
                let document = try VibeTransferDocument.decode(from: rawData)
                return .vibeDocument(document, suggestedName: suggestedName)
            } catch {
                throw .vibeError(error)
            }
        }

        // 3. 回退到 NovelAI 原图多通道元数据提取（PNG tEXt/zTXt/iTXt、EXIF、stealth_pngcomp）
        do throws(NovelImageMetadataError) {
            let loaded = try await ImageMetadataImportLoader.loadAndParse(from: rawData)
            return .imageMetadata(loaded.metadata, previewData: loaded.previewData)
        } catch {
            throw .metadataError(error)
        }
    }

    /// 从安全作用域文件 URL 后台读取并执行统一导入解析。
    @concurrent
    static func loadForRecipeTab(
        fromSecurityScopedURL url: URL
    ) async throws(ImportError) -> ImportResult {
        let rawData: Data
        do {
            rawData = try ImageMetadataImportLoader.readSecurityScopedFile(
                from: url,
                maxBytes: ImageMetadataImportLoader.maxExternalMediaBytes
            )
        } catch .fileTooLarge {
            throw .vibeError(.payloadTooLarge)
        } catch {
            throw .unreadableFile
        }
        let baseName = url.deletingPathExtension().lastPathComponent
        return try await loadForRecipeTab(from: rawData, suggestedName: baseName)
    }

    /// 供参考图面板与配方编辑器导入 `.naiv4vibe` / `.naiv4vibebundle`（也支持从 PNG 配方分享卡直接提取其中的 Vibe）。
    @concurrent
    static func loadVibeFiles(
        fromSecurityScopedURL url: URL
    ) async throws(ImportError) -> (files: [VibeTransferFile], suggestedName: String?) {
        let rawData: Data
        do {
            rawData = try ImageMetadataImportLoader.readSecurityScopedFile(
                from: url,
                maxBytes: ImageMetadataImportLoader.maxExternalMediaBytes
            )
        } catch .fileTooLarge {
            throw .vibeError(.payloadTooLarge)
        } catch {
            throw .unreadableFile
        }
        let baseName = url.deletingPathExtension().lastPathComponent
        return try await loadVibeFiles(from: rawData, suggestedName: baseName)
    }

    /// 从内存字节中提取一条或多条 `VibeTransferFile`（支持 `.naiv4vibe`、`.naiv4vibebundle` 与 PNG 配方分享卡）。
    @concurrent
    static func loadVibeFiles(
        from rawData: Data,
        suggestedName: String? = nil
    ) async throws(ImportError) -> (files: [VibeTransferFile], suggestedName: String?) {
        guard !rawData.isEmpty else {
            throw .vibeError(.emptyData)
        }

        // 支持从 PNG 配方卡直接提取内嵌 Vibe
        do throws(VibeTransferError) {
            let payload = try RecipePNGCardCodec.extract(fromPNG: rawData)
            let files = payload.vibes.compactMap(\.vibeFile)
            guard !files.isEmpty else {
                throw .emptyBundle
            }
            return (files, payload.name)
        } catch .invalidPNGData, .recipeChunkNotFound {
            // 非配方卡，继续按官方 JSON 解码
        } catch {
            throw .vibeError(error)
        }

        do throws(VibeTransferError) {
            let document = try VibeTransferDocument.decode(from: rawData)
            return (document.files, suggestedName)
        } catch {
            throw .vibeError(error)
        }
    }

    /// 供参考图面板后台安全作用域读取并解压官方 `reference_images.zip`（严禁在主线程同步读盘与解压）。
    @concurrent
    static func loadPreciseReferenceDocument(
        fromSecurityScopedURL url: URL
    ) async throws(PreciseReferenceDocumentError) -> PreciseReferenceDocument {
        let archiveData: Data
        do {
            archiveData = try ImageMetadataImportLoader.readSecurityScopedFile(
                from: url,
                maxBytes: ImageMetadataImportLoader.maxExternalArchiveBytes
            )
        } catch .fileTooLarge {
            throw .entryTooLarge
        } catch {
            throw .invalidArchive
        }
        guard !archiveData.isEmpty else {
            throw .invalidArchive
        }
        return try PreciseReferenceDocument.decode(from: archiveData)
    }

    /// 从剪贴板读取待导入字节：优先原始图像字节（保留 PNG 配方卡与原图元数据），否则尝试文本 JSON（`.naiv4vibe`）。
    @MainActor
    static func extractPasteboardImportData() -> Data? {
        if let imageData = ImageMetadataImportLoader.extractPasteboardImageData(), !imageData.isEmpty {
            return imageData
        }
        if let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
            text.hasPrefix("{"),
            let data = text.data(using: .utf8),
            !data.isEmpty
        {
            return data
        }
        return nil
    }

    static func userFacingMessage(for error: ImportError) -> String {
        switch error {
        case .unreadableFile:
            return String(localized: "无法读取所选文件")
        case .vibeError(let vibeError):
            return userFacingMessage(for: vibeError)
        case .metadataError(let metadataError):
            return ImageMetadataImportLoader.userFacingMessage(for: metadataError)
        }
    }

    static func userFacingMessage(for error: VibeTransferError) -> String {
        switch error {
        case .emptyData:
            return String(localized: "所选文件内容为空")
        case .payloadTooLarge:
            return String(localized: "文件体积超出 16 MB 上限")
        case .invalidJSON:
            return String(localized: "文件格式损坏，无法解析")
        case .unsupportedIdentifier:
            return String(localized: "不支持的文件格式，请选择配方卡或 .naiv4vibe 文件")
        case .unsupportedVersion:
            return String(localized: "文件版本暂不支持")
        case .invalidBase64Encoding:
            return String(localized: "文件中的预编码数据损坏")
        case .emptyBundle:
            return String(localized: "文件中不包含可用的风格参考")
        case .invalidPNGData, .recipeChunkNotFound:
            return String(localized: "未在图片中检测到配方或 NovelAI 参数")
        }
    }

    private static func looksLikeJSONObject(_ data: Data) -> Bool {
        for byte in data.prefix(64) {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                continue
            }
            return byte == 0x7B  // '{'
        }
        return false
    }
}
