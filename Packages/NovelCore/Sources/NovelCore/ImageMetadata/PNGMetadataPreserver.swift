import Foundation

/// 零像素解码的 PNG 文本元数据块搬运器：
/// 将源图 PNG 中的 `tEXt` / `zTXt` / `iTXt` 块（如 NovelAI `Comment`、`Description`、`Software`、`Source`）
/// 原样注入目标 PNG 的 `IEND` 块之前，使本地超分后的高清 PNG 继续保持完整的可复现生成信息。
public enum PNGMetadataPreserver {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let maxPreservedChunks = 64
    private static let maxPreservedTotalBytes = 8 * 1024 * 1024

    /// 若 `sourceData` 与 `destinationPNG` 均为合法 PNG，则将源图中的文本元数据块无损复制到目标 PNG；
    /// 若源图不含文本块或非 PNG，则直接返回原样 `destinationPNG`。
    public static func copyTextChunks(from sourceData: Data, intoPNG destinationPNG: Data) -> Data {
        guard isPNG(sourceData), isPNG(destinationPNG) else {
            return destinationPNG
        }
        let sourceChunks = extractRawTextChunks(from: sourceData)
        guard !sourceChunks.isEmpty else {
            return destinationPNG
        }

        return destinationPNG.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard let baseAddress = bytes.baseAddress else {
                return destinationPNG
            }

            let existingKeywords = extractKeywords(from: bytes)
            let chunksToInject = sourceChunks.filter { chunk in
                guard let keyword = chunk.keyword else { return true }
                return !existingKeywords.contains(keyword)
            }
            guard !chunksToInject.isEmpty else {
                return destinationPNG
            }

            let extraBytes = chunksToInject.reduce(0) { $0 + $1.rawBytes.count }
            var rebuilt = Data(pngSignature)
            rebuilt.reserveCapacity(destinationPNG.count + extraBytes)

            var offset = pngSignature.count
            var foundIEND = false

            while offset + 12 <= bytes.count {
                let length = Int(readBigEndianUInt32(bytes, at: offset))
                let typeStart = offset + 4
                let dataStart = offset + 8
                guard length >= 0, dataStart <= bytes.count, length <= bytes.count - dataStart - 4 else {
                    return destinationPNG
                }
                let chunkEnd = dataStart + length + 4
                let chunkType = String(decoding: bytes[typeStart..<(typeStart + 4)], as: UTF8.self)

                if chunkType == "IEND" {
                    foundIEND = true
                    for chunk in chunksToInject {
                        rebuilt.append(chunk.rawBytes)
                    }
                    rebuilt.append(baseAddress.advanced(by: offset), count: chunkEnd - offset)
                    break
                }

                rebuilt.append(baseAddress.advanced(by: offset), count: chunkEnd - offset)
                offset = chunkEnd
            }

            return foundIEND ? rebuilt : destinationPNG
        }
    }

    // MARK: - Helpers

    private struct RawTextChunk {
        let keyword: String?
        let rawBytes: Data
    }

    private static func isPNG(_ data: Data) -> Bool {
        data.count >= pngSignature.count && data.prefix(pngSignature.count).elementsEqual(pngSignature)
    }

    private static func extractRawTextChunks(from data: Data) -> [RawTextChunk] {
        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard let baseAddress = bytes.baseAddress else { return [] }
            var chunks: [RawTextChunk] = []
            var totalBytes = 0
            var offset = pngSignature.count

            while offset + 12 <= bytes.count {
                let length = Int(readBigEndianUInt32(bytes, at: offset))
                let typeStart = offset + 4
                let dataStart = offset + 8
                guard length >= 0, dataStart <= bytes.count, length <= bytes.count - dataStart - 4 else {
                    break
                }
                let chunkEnd = dataStart + length + 4
                let chunkType = String(decoding: bytes[typeStart..<(typeStart + 4)], as: UTF8.self)

                if chunkType == "tEXt" || chunkType == "zTXt" || chunkType == "iTXt" {
                    let chunkByteCount = chunkEnd - offset
                    if chunks.count < maxPreservedChunks, totalBytes + chunkByteCount <= maxPreservedTotalBytes {
                        let keyword = extractKeyword(from: bytes[dataStart..<(dataStart + length)])
                        let raw = Data(bytes: baseAddress.advanced(by: offset), count: chunkByteCount)
                        chunks.append(RawTextChunk(keyword: keyword, rawBytes: raw))
                        totalBytes += chunkByteCount
                    }
                } else if chunkType == "IEND" {
                    break
                }

                offset = chunkEnd
            }

            return chunks
        }
    }

    private static func extractKeywords(from bytes: UnsafeBufferPointer<UInt8>) -> Set<String> {
        var keywords: Set<String> = []
        var offset = pngSignature.count
        while offset + 12 <= bytes.count {
            let length = Int(readBigEndianUInt32(bytes, at: offset))
            let typeStart = offset + 4
            let dataStart = offset + 8
            guard length >= 0, dataStart <= bytes.count, length <= bytes.count - dataStart - 4 else {
                break
            }
            let chunkEnd = dataStart + length + 4
            let chunkType = String(decoding: bytes[typeStart..<(typeStart + 4)], as: UTF8.self)
            if chunkType == "tEXt" || chunkType == "zTXt" || chunkType == "iTXt",
                let keyword = extractKeyword(from: bytes[dataStart..<(dataStart + length)])
            {
                keywords.insert(keyword)
            } else if chunkType == "IEND" {
                break
            }
            offset = chunkEnd
        }
        return keywords
    }

    private static func extractKeyword(from slice: Slice<UnsafeBufferPointer<UInt8>>) -> String? {
        guard let nulIndex = slice.firstIndex(of: 0), nulIndex > slice.startIndex else {
            return nil
        }
        return String(decoding: slice[slice.startIndex..<nulIndex], as: UTF8.self)
    }

    private static func readBigEndianUInt32(_ bytes: UnsafeBufferPointer<UInt8>, at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }
}
