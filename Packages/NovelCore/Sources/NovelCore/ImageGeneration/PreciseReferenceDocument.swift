import Foundation
import ZIPFoundation

/// 官方 `reference_images.zip` 单条精准参考记录（保留原文件名、启用状态与完整参数）。
public struct PreciseReferenceEntry: Equatable, Hashable, Sendable {
    public var filename: String
    public var reference: DirectorReference

    /// 与 `reference.isEnabled` 保持单源同步，避免导入导出启用态分裂。
    public var enabled: Bool {
        get { reference.isEnabled }
        set { reference.isEnabled = newValue }
    }

    public init(filename: String, enabled: Bool = true, reference: DirectorReference) {
        self.filename = filename
        var synced = reference
        synced.isEnabled = enabled
        self.reference = synced
    }
}

/// 解析或写出官方 `reference_images.zip` 归档时的类型化错误。
public enum PreciseReferenceDocumentError: Error, Equatable, Sendable {
    case invalidArchive
    case missingManifest
    case malformedManifest
    case invalidFilename(index: Int)
    case missingImage(index: Int)
    case nonFiniteValue(index: Int)
    case tooManyEntries(count: Int)
    case entryTooLarge
    case encodeFailed
}

/// NovelAI 官方 `reference_images.zip` 本地导入/导出编解码器（`metadata.json` + 原始图片条目）。
public struct PreciseReferenceDocument: Equatable, Sendable {
    public static let manifestFilename = "metadata.json"
    public static let defaultArchiveFilename = "reference_images.zip"
    public static let maxManifestBytes = 2 * 1024 * 1024

    public var entries: [PreciseReferenceEntry]

    public init(entries: [PreciseReferenceEntry] = []) {
        self.entries = entries
    }

    private struct ManifestEntry: Codable {
        var filename: String
        var description: DirectorReference.Kind
        var informationExtracted: Double
        var fidelity: Double
        var strength: Double
        var enabled: Bool?

        enum CodingKeys: String, CodingKey {
            case filename
            case description
            case informationExtracted = "information_extracted"
            case fidelity
            case strength
            case enabled
        }
    }

    /// 从官方 `reference_images.zip` 字节解包精准参考条目（保留原始清单顺序与启用状态）。
    public static func decode(from data: Data) throws(PreciseReferenceDocumentError) -> PreciseReferenceDocument {
        let zipEntries: [ZipArchiveEntry]
        do {
            zipEntries = try ZipArchiveReader.extractEntries(from: data)
        } catch .entryTooLarge {
            throw .entryTooLarge
        } catch {
            throw .invalidArchive
        }

        var entryByName: [String: Data] = [:]
        entryByName.reserveCapacity(zipEntries.count)
        for entry in zipEntries {
            entryByName[entry.filename] = entry.data
        }

        guard let manifestData = entryByName[manifestFilename] else {
            throw .missingManifest
        }
        guard manifestData.count <= maxManifestBytes else {
            throw .entryTooLarge
        }

        let manifest: [ManifestEntry]
        do {
            manifest = try JSONDecoder().decode([ManifestEntry].self, from: manifestData)
        } catch {
            throw .malformedManifest
        }

        guard manifest.count <= DirectorReference.maxCount else {
            throw .tooManyEntries(count: manifest.count)
        }

        var results: [PreciseReferenceEntry] = []
        results.reserveCapacity(manifest.count)

        for (index, item) in manifest.enumerated() {
            guard item.informationExtracted.isFinite,
                item.fidelity.isFinite,
                item.strength.isFinite
            else {
                throw .nonFiniteValue(index: index)
            }
            guard isValidImageFilename(item.filename) else {
                throw .invalidFilename(index: index)
            }
            guard let imageData = entryByName[item.filename], !imageData.isEmpty else {
                throw .missingImage(index: index)
            }

            let isEnabled = item.enabled ?? true
            let reference = DirectorReference(
                imageData: imageData,
                kind: item.description,
                strength: item.strength,
                fidelity: item.fidelity,
                informationExtracted: item.informationExtracted,
                isEnabled: isEnabled
            )
            results.append(
                PreciseReferenceEntry(
                    filename: item.filename,
                    enabled: isEnabled,
                    reference: reference
                )
            )
        }

        return PreciseReferenceDocument(entries: results)
    }

    /// 将当前精准参考条目打包为官方兼容的 `reference_images.zip` 字节（自动去重文件名并显式写入 `enabled`）。
    public func encode() throws(PreciseReferenceDocumentError) -> Data {
        guard entries.count <= DirectorReference.maxCount else {
            throw .tooManyEntries(count: entries.count)
        }

        let archive: Archive
        do {
            archive = try Archive(accessMode: .create)
        } catch {
            throw .encodeFailed
        }

        var usedNames: Set<String> = [Self.manifestFilename.lowercased()]
        var manifestEntries: [ManifestEntry] = []
        manifestEntries.reserveCapacity(entries.count)
        var imagePayloads: [(name: String, data: Data)] = []
        imagePayloads.reserveCapacity(entries.count)

        for (index, entry) in entries.enumerated() {
            let ref = entry.reference
            guard ref.strength.isFinite, ref.fidelity.isFinite, ref.informationExtracted.isFinite else {
                throw .nonFiniteValue(index: index)
            }
            guard !ref.imageData.isEmpty else {
                throw .missingImage(index: index)
            }

            let uniqueName = Self.makeUniqueFilename(
                preferred: entry.filename,
                index: index,
                imageData: ref.imageData,
                usedLowercasedNames: &usedNames
            )
            manifestEntries.append(
                ManifestEntry(
                    filename: uniqueName,
                    description: ref.kind,
                    informationExtracted: ref.informationExtracted,
                    fidelity: ref.fidelity,
                    strength: ref.strength,
                    enabled: entry.enabled
                )
            )
            imagePayloads.append((name: uniqueName, data: ref.imageData))
        }

        let manifestData: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            manifestData = try encoder.encode(manifestEntries)
        } catch {
            throw .encodeFailed
        }

        do {
            try addEntry(named: Self.manifestFilename, data: manifestData, method: .deflate, to: archive)
            for item in imagePayloads {
                // 图片已自带压缩（PNG/JPEG/WebP），采用 stored 减少无谓 CPU 耗时
                try addEntry(named: item.name, data: item.data, method: .none, to: archive)
            }
        } catch {
            throw .encodeFailed
        }

        guard let archiveData = archive.data else {
            throw .encodeFailed
        }
        return archiveData
    }

    private func addEntry(
        named path: String,
        data: Data,
        method: CompressionMethod,
        to archive: Archive
    ) throws {
        try archive.addEntry(
            with: path,
            type: .file,
            uncompressedSize: Int64(data.count),
            compressionMethod: method
        ) { position, size in
            let start = Int(position)
            let end = min(start + size, data.count)
            return data.subdata(in: start..<end)
        }
    }

    private static func isValidImageFilename(_ name: String) -> Bool {
        guard !name.isEmpty,
            name.lowercased() != manifestFilename,
            !name.contains("/"),
            !name.contains("\\"),
            name != ".",
            name != "..",
            !name.contains("..")
        else {
            return false
        }
        return true
    }

    private static func makeUniqueFilename(
        preferred: String,
        index: Int,
        imageData: Data,
        usedLowercasedNames: inout Set<String>
    ) -> String {
        let defaultExt: String =
            switch ImagePayloadDecoder.detectImageFormat(in: imageData) {
            case .png: "png"
            case .webp: "webp"
            case .jpeg: "jpg"
            case nil: "png"
            }

        let trimmed = preferred.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = isValidImageFilename(trimmed) ? trimmed : "reference_\(index + 1).\(defaultExt)"
        if usedLowercasedNames.insert(candidate.lowercased()).inserted {
            return candidate
        }

        let url = URL(fileURLWithPath: candidate)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? defaultExt : url.pathExtension
        var suffix = 2
        while true {
            let next = "\(stem)_\(suffix).\(ext)"
            if usedLowercasedNames.insert(next.lowercased()).inserted {
                return next
            }
            suffix += 1
        }
    }
}
