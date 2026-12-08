import Foundation
import ZIPFoundation

/// 基于成熟开源库 `ZIPFoundation` 的内存 ZIP 解包器，保留路径穿越与解压体积保护。
public enum ZipArchiveReader {
    /// 单条目与单归档允许的最大解压字节数（64 MiB），防止恶意 Zip Bomb。
    public static let maxEntryBytes = 64 * 1024 * 1024
    /// 单归档允许的最大条目数，防止海量 0 字节条目消耗 CPU 与内存。
    public static let maxEntryCount = 256

    /// 从内存中的 ZIP 数据提取全部普通文件条目（跳过目录条目）。
    public static func extractEntries(from rawData: Data) throws(ZipArchiveError) -> [ZipArchiveEntry] {
        let archive: Archive
        do {
            archive = try Archive(data: rawData, accessMode: .read)
        } catch let error as Archive.ArchiveError {
            throw mapArchiveError(error)
        } catch {
            throw .invalidArchive
        }

        var entries: [ZipArchiveEntry] = []
        var totalDecodedBytes = 0
        var inspectedEntryCount = 0

        for entry in archive {
            inspectedEntryCount += 1
            guard inspectedEntryCount <= maxEntryCount else {
                throw .entryTooLarge
            }
            guard isSafeRelativePath(entry.path) else {
                throw .unsafeEntryPath
            }
            guard entry.type == .file else {
                continue
            }
            guard entry.uncompressedSize <= Int64(maxEntryBytes) else {
                throw .entryTooLarge
            }

            var extracted = Data()
            extracted.reserveCapacity(Int(min(entry.uncompressedSize, 4 * 1024 * 1024)))
            do {
                _ = try archive.extract(entry) { chunk in
                    if extracted.count + chunk.count > maxEntryBytes
                        || totalDecodedBytes + extracted.count + chunk.count > maxEntryBytes
                    {
                        throw ZipArchiveError.entryTooLarge
                    }
                    extracted.append(chunk)
                }
            } catch let zipErr as ZipArchiveError {
                throw zipErr
            } catch let archiveErr as Archive.ArchiveError {
                throw mapArchiveError(archiveErr)
            } catch {
                throw .decompressionFailed
            }

            totalDecodedBytes += extracted.count
            entries.append(ZipArchiveEntry(filename: entry.path, data: extracted))
        }

        return entries
    }

    private static func mapArchiveError(_ error: Archive.ArchiveError) -> ZipArchiveError {
        switch error {
        case .missingEndOfCentralDirectoryRecord:
            return .invalidArchive
        case .invalidCompressionMethod:
            return .unsupportedCompressionMethod(UInt16.max)
        case .invalidEntryPath, .uncontainedSymlink:
            return .unsafeEntryPath
        case .invalidEntrySize:
            return .entryTooLarge
        case .invalidCRC32:
            return .decompressionFailed
        default:
            return .corruptedEntry
        }
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else {
            return false
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        return !segments.contains("..")
    }
}
