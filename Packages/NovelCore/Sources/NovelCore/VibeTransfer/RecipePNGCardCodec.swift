import Foundation
import zlib

/// PNG 配方分享卡的零像素解码块编解码器：
/// 将 `RecipeCardPayload` 以压缩 `iTXt` 块（关键字 `"NovelNativeRecipe"`）无损嵌入 PNG 或从中提取。
public enum RecipePNGCardCodec {
    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let descriptionKeyword = "Description"
    private typealias ByteSlice = Slice<UnsafeBufferPointer<UInt8>>

    /// 将配方载荷以压缩 `iTXt` 块幂等嵌入合法 PNG 字节（自动替换旧同名块并插入到 `IEND` 之前）。
    public static func embed(
        _ payload: RecipeCardPayload,
        intoPNG pngData: Data
    ) throws(VibeTransferError) -> Data {
        try payload.validate()
        guard pngData.count >= pngSignature.count,
            pngData.prefix(pngSignature.count).elementsEqual(pngSignature)
        else {
            throw .invalidPNGData
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData: Data
        do {
            jsonData = try encoder.encode(payload)
        } catch {
            throw .invalidJSON
        }

        guard let compressedJSON = deflateZlib(jsonData) else {
            throw .invalidJSON
        }

        let result: Result<Data, VibeTransferError> = pngData.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard let baseAddress = bytes.baseAddress else {
                return .failure(.invalidPNGData)
            }
            var offset = pngSignature.count
            var rebuilt = Data(pngSignature)
            rebuilt.reserveCapacity(pngData.count + compressedJSON.count + 256)

            var foundIEND = false
            var hasDescriptionChunk = false

            while offset + 12 <= bytes.count {
                let chunkLength = Int(readBigEndianUInt32(bytes, at: offset))
                let typeStart = offset + 4
                let dataStart = offset + 8
                guard chunkLength >= 0, dataStart <= bytes.count, chunkLength <= bytes.count - dataStart - 4 else {
                    return .failure(.invalidPNGData)
                }
                let chunkEnd = dataStart + chunkLength + 4
                let chunkType = String(decoding: bytes[typeStart..<(typeStart + 4)], as: UTF8.self)
                let chunkDataSlice = bytes[dataStart..<(dataStart + chunkLength)]

                if chunkType == "iTXt" || chunkType == "zTXt" || chunkType == "tEXt",
                    let keyword = extractKeyword(from: chunkDataSlice)
                {
                    if keyword == RecipeCardPayload.pngKeyword {
                        offset = chunkEnd
                        continue
                    }
                    if keyword == descriptionKeyword {
                        hasDescriptionChunk = true
                    }
                }

                if chunkType == "IEND" {
                    foundIEND = true
                    let trimmedPrompt = payload.positivePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !hasDescriptionChunk && !trimmedPrompt.isEmpty {
                        let descriptionChunk = makeUncompressedITXtChunk(
                            keyword: descriptionKeyword,
                            text: trimmedPrompt
                        )
                        rebuilt.append(descriptionChunk)
                    }

                    let recipeChunk = makeCompressedITXtChunk(
                        keyword: RecipeCardPayload.pngKeyword,
                        compressedUTF8Payload: compressedJSON
                    )
                    rebuilt.append(recipeChunk)
                    rebuilt.append(baseAddress.advanced(by: offset), count: chunkEnd - offset)
                    break
                }

                rebuilt.append(baseAddress.advanced(by: offset), count: chunkEnd - offset)
                offset = chunkEnd
            }

            guard foundIEND else {
                return .failure(.invalidPNGData)
            }
            return .success(rebuilt)
        }

        switch result {
        case .success(let rebuilt):
            return rebuilt
        case .failure(let error):
            throw error
        }
    }

    /// 零像素解码扫描 PNG 文本块，提取并校验内嵌的 `RecipeCardPayload`。
    public static func extract(
        fromPNG data: Data,
        maxBytes: Int = VibeTransferDocument.defaultMaxBytes
    ) throws(VibeTransferError) -> RecipeCardPayload {
        guard !data.isEmpty else {
            throw .emptyData
        }
        guard data.count >= pngSignature.count,
            data.prefix(pngSignature.count).elementsEqual(pngSignature)
        else {
            throw .invalidPNGData
        }

        let extractedJSONResult: Result<Data, VibeTransferError> = data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var offset = pngSignature.count

            while offset + 12 <= bytes.count {
                let chunkLength = Int(readBigEndianUInt32(bytes, at: offset))
                let typeStart = offset + 4
                let dataStart = offset + 8
                guard chunkLength >= 0, dataStart <= bytes.count, chunkLength <= bytes.count - dataStart - 4 else {
                    break
                }
                let chunkType = String(decoding: bytes[typeStart..<(typeStart + 4)], as: UTF8.self)
                let payloadSlice = bytes[dataStart..<(dataStart + chunkLength)]

                do throws(VibeTransferError) {
                    if let extractedJSON = try extractRecipeJSONIfMatching(
                        chunkType: chunkType,
                        payloadSlice: payloadSlice,
                        maxDecompressedBytes: maxBytes
                    ) {
                        return .success(extractedJSON)
                    }
                } catch {
                    return .failure(error)
                }

                if chunkType == "IEND" {
                    break
                }
                offset = dataStart + chunkLength + 4
            }

            return .failure(.recipeChunkNotFound)
        }

        let extractedJSON: Data
        switch extractedJSONResult {
        case .success(let json):
            extractedJSON = json
        case .failure(let error):
            throw error
        }

        let decoded: RecipeCardPayload
        do {
            decoded = try JSONDecoder().decode(RecipeCardPayload.self, from: extractedJSON)
        } catch {
            throw .invalidJSON
        }
        try decoded.validate()
        return decoded
    }

    // MARK: - PNG Chunk Helpers

    private static func extractRecipeJSONIfMatching(
        chunkType: String,
        payloadSlice: ByteSlice,
        maxDecompressedBytes: Int
    ) throws(VibeTransferError) -> Data? {
        switch chunkType {
        case "iTXt":
            guard let keyNul = payloadSlice.firstIndex(of: 0) else { return nil }
            let key = String(decoding: payloadSlice[payloadSlice.startIndex..<keyNul], as: UTF8.self)
            guard key == RecipeCardPayload.pngKeyword else { return nil }

            let compFlagIndex = payloadSlice.index(after: keyNul)
            guard compFlagIndex < payloadSlice.endIndex else { throw .invalidJSON }
            let compFlag = payloadSlice[compFlagIndex]

            let compMethodIndex = payloadSlice.index(after: compFlagIndex)
            guard compMethodIndex < payloadSlice.endIndex else { throw .invalidJSON }

            let langStart = payloadSlice.index(after: compMethodIndex)
            guard langStart < payloadSlice.endIndex,
                let langNul = payloadSlice[langStart..<payloadSlice.endIndex].firstIndex(of: 0)
            else {
                throw .invalidJSON
            }

            let transStart = payloadSlice.index(after: langNul)
            guard transStart < payloadSlice.endIndex,
                let transNul = payloadSlice[transStart..<payloadSlice.endIndex].firstIndex(of: 0)
            else {
                throw .invalidJSON
            }

            let textStart = payloadSlice.index(after: transNul)
            let textData = Data(payloadSlice[textStart..<payloadSlice.endIndex])
            if compFlag == 1 {
                return try inflateZlib(textData, maxBytes: maxDecompressedBytes)
            }
            guard textData.count <= maxDecompressedBytes else {
                throw .payloadTooLarge
            }
            return textData

        case "zTXt":
            guard let keyNul = payloadSlice.firstIndex(of: 0) else { return nil }
            let key = String(decoding: payloadSlice[payloadSlice.startIndex..<keyNul], as: UTF8.self)
            guard key == RecipeCardPayload.pngKeyword else { return nil }
            let methodIndex = payloadSlice.index(after: keyNul)
            guard methodIndex < payloadSlice.endIndex, payloadSlice[methodIndex] == 0 else {
                throw .invalidJSON
            }
            let compStart = payloadSlice.index(after: methodIndex)
            guard compStart < payloadSlice.endIndex else {
                throw .invalidJSON
            }
            return try inflateZlib(
                Data(payloadSlice[compStart..<payloadSlice.endIndex]),
                maxBytes: maxDecompressedBytes
            )

        case "tEXt":
            guard let keyNul = payloadSlice.firstIndex(of: 0) else { return nil }
            let key = String(decoding: payloadSlice[payloadSlice.startIndex..<keyNul], as: UTF8.self)
            guard key == RecipeCardPayload.pngKeyword else { return nil }
            let textData = Data(payloadSlice[payloadSlice.index(after: keyNul)..<payloadSlice.endIndex])
            guard textData.count <= maxDecompressedBytes else {
                throw .payloadTooLarge
            }
            return textData

        default:
            return nil
        }
    }

    private static func extractKeyword(from slice: ByteSlice) -> String? {
        guard let nulIndex = slice.firstIndex(of: 0) else { return nil }
        return String(decoding: slice[slice.startIndex..<nulIndex], as: UTF8.self)
    }

    private static func makeCompressedITXtChunk(keyword: String, compressedUTF8Payload: Data) -> Data {
        var body = Data(keyword.utf8)
        body.append(contentsOf: [0x00, 0x01, 0x00, 0x00, 0x00])
        body.append(compressedUTF8Payload)
        return makeChunk(type: "iTXt", data: body)
    }

    private static func makeUncompressedITXtChunk(keyword: String, text: String) -> Data {
        var body = Data(keyword.utf8)
        body.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00])
        body.append(contentsOf: text.utf8)
        return makeChunk(type: "iTXt", data: body)
    }

    private static func makeChunk(type: String, data: Data) -> Data {
        let typeBytes = Array(type.utf8)
        var chunk = Data()
        chunk.reserveCapacity(12 + data.count)
        appendBigEndianUInt32(UInt32(data.count), to: &chunk)
        chunk.append(contentsOf: typeBytes)
        chunk.append(data)

        var crcValue = uLong(0)
        crcValue = typeBytes.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return crcValue }
            return crc32(crcValue, baseAddress, uInt(buffer.count))
        }
        crcValue = data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return crcValue
            }
            return crc32(crcValue, baseAddress, uInt(rawBuffer.count))
        }
        appendBigEndianUInt32(UInt32(truncatingIfNeeded: crcValue), to: &chunk)
        return chunk
    }

    private static func readBigEndianUInt32(_ bytes: UnsafeBufferPointer<UInt8>, at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func appendBigEndianUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    // MARK: - System zlib Helpers

    private static func deflateZlib(_ input: Data) -> Data? {
        guard !input.isEmpty else { return nil }
        var stream = z_stream()
        let initStatus = deflateInit_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        return input.withUnsafeBytes { rawBuffer -> Data? in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return nil
            }
            stream.next_in = UnsafeMutablePointer(mutating: baseAddress)
            stream.avail_in = uInt(rawBuffer.count)

            while true {
                let status: Int32 = chunk.withUnsafeMutableBytes { outBuffer in
                    stream.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(outBuffer.count)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = chunk.count - Int(stream.avail_out)
                if produced > 0 {
                    output.append(chunk, count: produced)
                }
                if status == Z_STREAM_END {
                    return output
                }
                if status != Z_OK {
                    return nil
                }
            }
        }
    }

    private static func inflateZlib(_ compressed: Data, maxBytes: Int) throws(VibeTransferError) -> Data {
        guard !compressed.isEmpty else { throw .invalidJSON }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { throw .invalidJSON }
        defer { inflateEnd(&stream) }

        var output = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        let result: Result<Data, VibeTransferError> = compressed.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return .failure(.invalidJSON)
            }
            stream.next_in = UnsafeMutablePointer(mutating: baseAddress)
            stream.avail_in = uInt(rawBuffer.count)

            while true {
                let status: Int32 = chunk.withUnsafeMutableBytes { outBuffer in
                    stream.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(outBuffer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunk.count - Int(stream.avail_out)
                if produced > 0 {
                    if output.count + produced > maxBytes {
                        return .failure(.payloadTooLarge)
                    }
                    output.append(chunk, count: produced)
                }
                if status == Z_STREAM_END {
                    return .success(output)
                }
                if status != Z_OK {
                    return .failure(.invalidJSON)
                }
                if produced == 0 && stream.avail_in == 0 {
                    return .failure(.invalidJSON)
                }
            }
        }
        switch result {
        case .success(let data):
            return data
        case .failure(let error):
            throw error
        }
    }
}
