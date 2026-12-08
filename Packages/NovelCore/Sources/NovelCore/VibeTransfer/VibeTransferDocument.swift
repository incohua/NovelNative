import Foundation

/// 官方 `.naiv4vibe`（单文件）与 `.naiv4vibebundle`（合集）统一编解码文档。
public enum VibeTransferDocument: Equatable, Sendable {
    public static let defaultMaxBytes = 16_777_216

    case single(VibeTransferFile)
    case bundle(VibeTransferBundle)

    /// 展开后的 Vibe 文件列表（单文件返回 1 项，合集返回全部条目）。
    public var files: [VibeTransferFile] {
        switch self {
        case .single(let file):
            return [file]
        case .bundle(let bundle):
            return bundle.vibes
        }
    }

    /// 建议的文件扩展名（`naiv4vibe` 或 `naiv4vibebundle`）。
    public var fileExtension: String {
        switch self {
        case .single:
            return "naiv4vibe"
        case .bundle:
            return "naiv4vibebundle"
        }
    }

    private struct EnvelopeHeader: Decodable {
        var identifier: String
        var version: Int
    }

    /// 从原始 JSON 字节解码并校验 `.naiv4vibe` 或 `.naiv4vibebundle`。
    public static func decode(
        from data: Data,
        maxBytes: Int = defaultMaxBytes
    ) throws(VibeTransferError) -> VibeTransferDocument {
        guard !data.isEmpty else {
            throw .emptyData
        }
        guard data.count <= maxBytes else {
            throw .payloadTooLarge
        }

        let decoder = JSONDecoder()
        let header: EnvelopeHeader
        do {
            header = try decoder.decode(EnvelopeHeader.self, from: data)
        } catch {
            throw .invalidJSON
        }

        switch header.identifier {
        case VibeTransferFile.expectedIdentifier:
            guard header.version == VibeTransferFile.supportedVersion else {
                throw .unsupportedVersion(header.version)
            }
            let file: VibeTransferFile
            do {
                file = try decoder.decode(VibeTransferFile.self, from: data)
            } catch {
                throw .invalidJSON
            }
            try file.validate()
            return .single(file)

        case VibeTransferBundle.expectedIdentifier:
            guard header.version == VibeTransferBundle.supportedVersion else {
                throw .unsupportedVersion(header.version)
            }
            let bundle: VibeTransferBundle
            do {
                bundle = try decoder.decode(VibeTransferBundle.self, from: data)
            } catch {
                throw .invalidJSON
            }
            try bundle.validate()
            return .bundle(bundle)

        default:
            throw .unsupportedIdentifier(header.identifier)
        }
    }

    /// 序列化为官方兼容 JSON 字节（序列化前执行结构校验）。
    public func encode(prettyPrinted: Bool = false) throws(VibeTransferError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = prettyPrinted ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        switch self {
        case .single(let file):
            try file.validate()
            do {
                return try encoder.encode(file)
            } catch {
                throw .invalidJSON
            }
        case .bundle(let bundle):
            try bundle.validate()
            do {
                return try encoder.encode(bundle)
            } catch {
                throw .invalidJSON
            }
        }
    }

    /// 根据条目数自动构造单文件（1 条）或合集（多条）导出文档。
    public static func makeExportDocument(
        from files: [VibeTransferFile]
    ) throws(VibeTransferError) -> VibeTransferDocument {
        guard !files.isEmpty else {
            throw .emptyBundle
        }
        for file in files {
            try file.validate()
        }
        if files.count == 1, let only = files.first {
            return .single(only)
        }
        return .bundle(VibeTransferBundle(vibes: files))
    }
}
