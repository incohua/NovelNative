import Foundation
import NovelCore
import UIKit
import UniformTypeIdentifiers

/// 跨生图页与配方页复用的原图元数据后台解析、统一媒体分流与轻量规整图生成工具。
nonisolated enum ImageMetadataImportLoader {
    struct LoadedResult: Equatable, Sendable {
        let metadata: NovelImageMetadata
        let previewData: Data?
    }

    /// 生成页统一选图/文件摄入后的智能分流结果。
    enum GenerateIntakeResult: Equatable, Sendable {
        case recipeCard(RecipeCardPayload)
        case vibeDocument(VibeTransferDocument)
        case imageWithMetadata(NovelImageMetadata, normalizedData: Data?)
        case plainImage(normalizedData: Data)
    }

    enum GenerateIntakeError: Error, Equatable, Sendable {
        case unreadableFile
        case vibeError(VibeTransferError)
        case invalidImage
    }

    @concurrent
    static func loadAndParse(from rawData: Data) async throws(NovelImageMetadataError) -> LoadedResult {
        let metadata = try NovelImageMetadataParser.parse(from: rawData)
        let previewData = await ReferenceImageNormalizer.normalizePickedImageData(
            rawData,
            maxPixelDimension: 1_024
        )
        return LoadedResult(metadata: metadata, previewData: previewData)
    }

    enum BoundedFileReadError: Error, Equatable, Sendable {
        case unreadableFile
        case fileTooLarge
    }

    static let maxExternalMediaBytes = 32 * 1024 * 1024
    static let maxExternalArchiveBytes = 64 * 1024 * 1024

    /// 以安全作用域受限读取本地文件：先校验 `isFileURL`、常规文件与元数据大小，再以 256 KiB 分块读取并实时强制上限，杜绝大文件 OOM。
    static func readSecurityScopedFile(
        from url: URL,
        maxBytes: Int
    ) throws(BoundedFileReadError) -> Data {
        guard url.isFileURL else {
            throw .unreadableFile
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let resourceValues = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) {
            if resourceValues.isRegularFile == false {
                throw .unreadableFile
            }
            if let fileSize = resourceValues.fileSize, fileSize > maxBytes {
                throw .fileTooLarge
            }
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw .unreadableFile
        }
        defer { try? handle.close() }

        let chunkSize = 262_144
        var buffer = Data()
        while true {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: chunkSize) ?? Data()
            } catch {
                throw .unreadableFile
            }
            if chunk.isEmpty {
                break
            }
            guard buffer.count + chunk.count <= maxBytes else {
                throw .fileTooLarge
            }
            buffer.append(chunk)
        }
        return buffer
    }

    @concurrent
    static func loadAndParse(fromSecurityScopedURL url: URL) async throws(NovelImageMetadataError) -> LoadedResult {
        let rawData: Data
        do {
            rawData = try readSecurityScopedFile(from: url, maxBytes: maxExternalMediaBytes)
        } catch {
            throw .invalidImageFormat
        }
        return try await loadAndParse(from: rawData)
    }

    /// 生成页「先选图、后分流」统一后台检测：按 PNG 配方分享卡 → `.naiv4vibe` → 含元数据原图 → 普通参考图顺序识别。
    @concurrent
    static func loadForGenerateIntake(from rawData: Data) async throws(GenerateIntakeError) -> GenerateIntakeResult {
        guard !rawData.isEmpty else {
            throw .invalidImage
        }

        // 1. PNG 配方分享卡
        do throws(VibeTransferError) {
            let payload = try RecipePNGCardCodec.extract(fromPNG: rawData)
            return .recipeCard(payload)
        } catch .invalidPNGData, .recipeChunkNotFound {
            // 普通图片或 JSON，继续后续检测
        } catch {
            throw .vibeError(error)
        }

        // 2. 官方 `.naiv4vibe` / `.naiv4vibebundle` JSON
        if looksLikeJSONObject(rawData) {
            do throws(VibeTransferError) {
                let document = try VibeTransferDocument.decode(from: rawData)
                return .vibeDocument(document)
            } catch {
                throw .vibeError(error)
            }
        }

        // 3. 先检测 NovelAI 原图元数据（零拷贝 PNG 块扫描 / 按列裁剪隐写），与图像归一化错峰执行以压低峰值内存
        let parsedMetadata = try? NovelImageMetadataParser.parse(from: rawData)

        // 4. 图像归一化（用于轻量预览与参考图复用，避免常驻未压缩大原图）
        let normalizedData = await ReferenceImageNormalizer.normalizePickedImageData(
            rawData,
            maxPixelDimension: 1_536
        )

        if let parsedMetadata {
            return .imageWithMetadata(parsedMetadata, normalizedData: normalizedData)
        }

        guard let normalizedData else {
            throw .invalidImage
        }
        return .plainImage(normalizedData: normalizedData)
    }

    /// 从安全作用域文件 URL 后台读取并执行生成页统一媒体识别。
    @concurrent
    static func loadForGenerateIntake(
        fromSecurityScopedURL url: URL
    ) async throws(GenerateIntakeError) -> GenerateIntakeResult {
        let rawData: Data
        do {
            rawData = try readSecurityScopedFile(from: url, maxBytes: maxExternalMediaBytes)
        } catch .fileTooLarge {
            throw .vibeError(.payloadTooLarge)
        } catch {
            throw .unreadableFile
        }
        return try await loadForGenerateIntake(from: rawData)
    }

    /// 从安全作用域文件 URL 后台读取原始图像字节（供看图反推流程消费，杜绝主线程磁盘 I/O）。
    @concurrent
    static func loadRawImageData(
        fromSecurityScopedURL url: URL
    ) async throws(GenerateIntakeError) -> Data {
        let rawData: Data
        do {
            rawData = try readSecurityScopedFile(from: url, maxBytes: maxExternalMediaBytes)
        } catch .fileTooLarge {
            throw .vibeError(.payloadTooLarge)
        } catch {
            throw .unreadableFile
        }
        guard !rawData.isEmpty else {
            throw .invalidImage
        }
        return rawData
    }

    /// 优先按原始 PNG / WebP 字节读取剪贴板，最大程度保留 PNG 文本块与 Alpha 隐写元数据。
    @MainActor
    static func extractPasteboardImageData() -> Data? {
        let pasteboard = UIPasteboard.general
        let preferredTypes = [
            UTType.png.identifier,
            UTType.webP.identifier,
            "org.webmproject.webp",
            UTType.image.identifier,
        ]
        for typeIdentifier in preferredTypes {
            if let data = pasteboard.data(forPasteboardType: typeIdentifier), !data.isEmpty {
                return data
            }
        }
        return pasteboard.image?.pngData()
    }

    static func userFacingMessage(for error: NovelImageMetadataError) -> String {
        switch error {
        case .emptyImageData, .invalidImageFormat:
            return String(localized: "无法读取所选图片文件")
        case .metadataNotFound:
            return String(localized: "未在图片中检测到 NovelAI 生成参数")
        case .malformedMetadata:
            return String(localized: "图片内的生成参数格式已损坏，无法解析")
        }
    }

    static func userFacingMessage(for error: GenerateIntakeError) -> String {
        switch error {
        case .unreadableFile:
            return String(localized: "无法打开所选文件")
        case .vibeError(let vibeError):
            return RecipeAndVibeImportLoader.userFacingMessage(for: vibeError)
        case .invalidImage:
            return String(localized: "无法读取或转换所选图片文件")
        }
    }

    private static func looksLikeJSONObject(_ data: Data) -> Bool {
        for byte in data.prefix(64) {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                continue
            }
            return byte == 0x7B
        }
        return false
    }
}
