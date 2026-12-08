import Compression
import CryptoKit
import Foundation

/// 基于系统 `Compression` 框架的 64 KB 分块流式 RFC 1952 GZIP 文件解压器，同步计算解压后文件的 SHA-256。
enum GzipFileDecompressor {
    struct OutputSummary: Sendable {
        var uncompressedBytes: Int64
        var sha256Hex: String
    }

    private static let bufferSize = 65_536
    private static let maxHeaderStringBytes = 4_096
    static let defaultMaxOutputBytes: Int64 = 512 * 1024 * 1024

    static func decompress(
        sourceURL: URL,
        destinationURL: URL,
        maxOutputBytes: Int64 = defaultMaxOutputBytes
    ) throws(CooccurrenceDataPackError) -> OutputSummary {
        let inputHandle: FileHandle
        do {
            inputHandle = try FileHandle(forReadingFrom: sourceURL)
        } catch {
            throw .ioFailed
        }
        defer { try? inputHandle.close() }

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            try? fileManager.removeItem(at: destinationURL)
        }
        guard fileManager.createFile(atPath: destinationURL.path, contents: nil) else {
            throw .ioFailed
        }

        let outputHandle: FileHandle
        do {
            outputHandle = try FileHandle(forWritingTo: destinationURL)
        } catch {
            throw .ioFailed
        }
        defer { try? outputHandle.close() }

        try skipGzipHeader(from: inputHandle)

        let srcBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer {
            srcBuffer.deallocate()
            dstBuffer.deallocate()
        }

        var stream = compression_stream(
            dst_ptr: dstBuffer,
            dst_size: bufferSize,
            src_ptr: UnsafePointer(srcBuffer),
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw .corruptedGzip
        }
        defer { compression_stream_destroy(&stream) }

        stream.src_ptr = UnsafePointer(srcBuffer)
        stream.src_size = 0
        stream.dst_ptr = dstBuffer
        stream.dst_size = bufferSize

        var outputHasher = SHA256()
        var totalWritten: Int64 = 0
        var reachedInputEOF = false

        enum StepOutcome {
            case continueLoop
            case finished(OutputSummary)
            case failure(CooccurrenceDataPackError)
        }

        while true {
            let outcome: StepOutcome = autoreleasepool {
                if Task.isCancelled {
                    return .failure(.cancelled)
                }
                if stream.src_size == 0 && !reachedInputEOF {
                    let chunk: Data
                    do {
                        chunk = try inputHandle.read(upToCount: bufferSize) ?? Data()
                    } catch {
                        return .failure(.ioFailed)
                    }
                    if chunk.isEmpty {
                        reachedInputEOF = true
                    } else {
                        chunk.copyBytes(to: srcBuffer, count: chunk.count)
                        stream.src_ptr = UnsafePointer(srcBuffer)
                        stream.src_size = chunk.count
                    }
                }

                let flags = reachedInputEOF ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                let status = compression_stream_process(&stream, flags)

                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    guard totalWritten + Int64(produced) <= maxOutputBytes else {
                        return .failure(.corruptedGzip)
                    }
                    let outputChunk = Data(bytes: dstBuffer, count: produced)
                    outputHasher.update(data: outputChunk)
                    do {
                        try outputHandle.write(contentsOf: outputChunk)
                    } catch {
                        return .failure(.ioFailed)
                    }
                    totalWritten += Int64(produced)
                    stream.dst_ptr = dstBuffer
                    stream.dst_size = bufferSize
                }

                switch status {
                case COMPRESSION_STATUS_OK:
                    if reachedInputEOF && stream.src_size == 0 && produced == 0 {
                        return .failure(.corruptedGzip)
                    }
                    return .continueLoop
                case COMPRESSION_STATUS_END:
                    let digestHex = DataPackFileHasher.hexString(from: outputHasher.finalize())
                    return .finished(OutputSummary(uncompressedBytes: totalWritten, sha256Hex: digestHex))
                default:
                    return .failure(.corruptedGzip)
                }
            }

            switch outcome {
            case .continueLoop:
                continue
            case .finished(let summary):
                return summary
            case .failure(let error):
                throw error
            }
        }
    }

    private static func skipGzipHeader(from handle: FileHandle) throws(CooccurrenceDataPackError) {
        let header = try readExact(count: 10, from: handle)
        guard header[0] == 0x1F, header[1] == 0x8B, header[2] == 0x08 else {
            throw .corruptedGzip
        }
        let flags = header[3]

        // FEXTRA (0x04)
        if (flags & 0x04) != 0 {
            let lenBytes = try readExact(count: 2, from: handle)
            let extraLength = Int(lenBytes[0]) | (Int(lenBytes[1]) << 8)
            if extraLength > 0 {
                _ = try readExact(count: extraLength, from: handle)
            }
        }

        // FNAME (0x08)
        if (flags & 0x08) != 0 {
            try skipZeroTerminatedString(from: handle)
        }

        // FCOMMENT (0x10)
        if (flags & 0x10) != 0 {
            try skipZeroTerminatedString(from: handle)
        }

        // FHCRC (0x02)
        if (flags & 0x02) != 0 {
            _ = try readExact(count: 2, from: handle)
        }
    }

    private static func readExact(count: Int, from handle: FileHandle) throws(CooccurrenceDataPackError) -> [UInt8] {
        var collected: [UInt8] = []
        collected.reserveCapacity(count)
        while collected.count < count {
            let chunk: Data
            do {
                chunk = try handle.read(upToCount: count - collected.count) ?? Data()
            } catch {
                throw .ioFailed
            }
            if chunk.isEmpty {
                throw .corruptedGzip
            }
            collected.append(contentsOf: chunk)
        }
        return collected
    }

    private static func skipZeroTerminatedString(from handle: FileHandle) throws(CooccurrenceDataPackError) {
        var count = 0
        while count < maxHeaderStringBytes {
            let byte = try readExact(count: 1, from: handle)
            if byte[0] == 0 {
                return
            }
            count += 1
        }
        throw .corruptedGzip
    }
}

/// 数据包文件流式 64 KB 分块 SHA-256 校验工具（使用 `autoreleasepool` 控制临时缓冲峰值，并支持任务取消检查）。
enum DataPackFileHasher {
    private static let chunkSize = 65_536

    static func sha256HexAndSize(of fileURL: URL) throws(CooccurrenceDataPackError) -> (sha256Hex: String, size: Int64)
    {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: fileURL)
        } catch {
            throw .ioFailed
        }
        defer { try? handle.close() }

        var hasher = SHA256()
        var totalBytes: Int64 = 0

        enum ReadStep {
            case continueLoop
            case eof
            case failure(CooccurrenceDataPackError)
        }

        while true {
            let step: ReadStep = autoreleasepool {
                if Task.isCancelled {
                    return .failure(.cancelled)
                }
                let chunk: Data
                do {
                    chunk = try handle.read(upToCount: chunkSize) ?? Data()
                } catch {
                    return .failure(.ioFailed)
                }
                if chunk.isEmpty {
                    return .eof
                }
                hasher.update(data: chunk)
                totalBytes += Int64(chunk.count)
                return .continueLoop
            }

            switch step {
            case .continueLoop:
                continue
            case .eof:
                return (hexString(from: hasher.finalize()), totalBytes)
            case .failure(let error):
                throw error
            }
        }
    }

    static func isValidSHA256Hex(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 64 else { return false }
        return trimmed.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x46)
                || (byte >= 0x61 && byte <= 0x66)
        }
    }

    static func isSafeSinglePathSegment(_ name: String) -> Bool {
        guard !name.isEmpty,
            name != ".",
            name != "..",
            !name.contains("/"),
            !name.contains("\\"),
            !name.contains("\0")
        else {
            return false
        }
        return true
    }

    static func hexString(from digest: SHA256.Digest) -> String {
        let hexChars: [Character] = [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
        ]
        var output = ""
        output.reserveCapacity(64)
        for byte in digest {
            output.append(hexChars[Int(byte >> 4)])
            output.append(hexChars[Int(byte & 0x0F)])
        }
        return output
    }
}
