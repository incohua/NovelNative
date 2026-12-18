import Foundation

/// 高吞吐块扫描 W3C SSE 解析器（每网络分片仅 1 次 Actor 隔离切换，按字节切片直接解码，避免多 MB Base64 图像流的重复拷贝）。
public actor SSELineParser {
    private static let maxBufferBytes = 40 * 1024 * 1024

    private let finalOnly: Bool
    private var lineBuffer = Data()
    private var sawCR = false
    private var pendingSingleData: Data?
    private var multiDataBuffer: Data?

    public init(finalOnly: Bool = false) {
        self.finalOnly = finalOnly
    }

    /// 喂入一块字节分片，按 W3C SSE 规范提取完整事件并解码为 `ImageStreamEvent`。
    public func append(_ chunk: Data) async throws(APIError) -> [ImageStreamEvent] {
        guard !Task.isCancelled, !chunk.isEmpty else {
            return []
        }

        var results: [ImageStreamEvent] = []
        let baseIndex = chunk.startIndex
        let totalCount = chunk.count
        var offset = 0

        if sawCR {
            sawCR = false
            if chunk[baseIndex] == 0x0A {
                offset = 1
            }
        }

        while offset < totalCount {
            guard let lineBreak = Self.nextLineBreak(in: chunk, from: offset) else {
                let sliceStart = chunk.index(baseIndex, offsetBy: offset)
                let remainingBytes = chunk.distance(from: sliceStart, to: chunk.endIndex)
                if lineBuffer.count + remainingBytes > Self.maxBufferBytes {
                    resetBuffers()
                    throw .invalidResponse
                }
                lineBuffer.append(chunk[sliceStart..<chunk.endIndex])
                break
            }

            let breakOffset = lineBreak.offset
            if lineBuffer.isEmpty {
                let lineStart = chunk.index(baseIndex, offsetBy: offset)
                let lineEnd = chunk.index(baseIndex, offsetBy: breakOffset)
                if let event = try processLine(chunk[lineStart..<lineEnd]) {
                    results.append(event)
                }
            } else {
                if breakOffset > offset {
                    let sliceStart = chunk.index(baseIndex, offsetBy: offset)
                    let sliceEnd = chunk.index(baseIndex, offsetBy: breakOffset)
                    let addedBytes = chunk.distance(from: sliceStart, to: sliceEnd)
                    if lineBuffer.count + addedBytes > Self.maxBufferBytes {
                        resetBuffers()
                        throw .invalidResponse
                    }
                    lineBuffer.append(chunk[sliceStart..<sliceEnd])
                }
                let completedLine = lineBuffer
                lineBuffer = Data()
                if let event = try processLine(completedLine) {
                    results.append(event)
                }
            }

            if lineBreak.isCR {
                let nextOffset = breakOffset + 1
                if nextOffset < totalCount {
                    let nextIndex = chunk.index(baseIndex, offsetBy: nextOffset)
                    offset = chunk[nextIndex] == 0x0A ? nextOffset + 1 : nextOffset
                } else {
                    sawCR = true
                    offset = totalCount
                }
            } else {
                offset = breakOffset + 1
            }
        }

        return results
    }

    /// 流结束时刷新尚未以空行收尾的末尾事件。
    public func finish() async throws(APIError) -> [ImageStreamEvent] {
        var results: [ImageStreamEvent] = []
        if !lineBuffer.isEmpty {
            let completedLine = lineBuffer
            lineBuffer = Data()
            if let event = try processLine(completedLine) {
                results.append(event)
            }
        }
        if let trailing = try flushCurrentEvent() {
            results.append(trailing)
        }
        sawCR = false
        return results
    }

    private func processLine(_ rawLine: Data) throws(APIError) -> ImageStreamEvent? {
        var slice = rawLine
        if slice.count >= 3 {
            let i0 = slice.startIndex
            let i1 = slice.index(after: i0)
            let i2 = slice.index(after: i1)
            if slice[i0] == 0xEF, slice[i1] == 0xBB, slice[i2] == 0xBF {
                slice = slice[slice.index(after: i2)...]
            }
        }

        if slice.isEmpty {
            return try flushCurrentEvent()
        }

        let start = slice.startIndex
        if slice[start] == 0x3A {
            return nil
        }

        guard let fieldValue = Self.extractDataFieldValue(from: slice) else {
            return nil
        }

        if var existingMulti = multiDataBuffer {
            if existingMulti.count + 1 + fieldValue.count > Self.maxBufferBytes {
                resetBuffers()
                throw .invalidResponse
            }
            existingMulti.append(0x0A)
            existingMulti.append(fieldValue)
            multiDataBuffer = existingMulti
        } else if let existingSingle = pendingSingleData {
            if existingSingle.count + 1 + fieldValue.count > Self.maxBufferBytes {
                resetBuffers()
                throw .invalidResponse
            }
            var combined = Data()
            combined.reserveCapacity(existingSingle.count + 1 + fieldValue.count)
            combined.append(existingSingle)
            combined.append(0x0A)
            combined.append(fieldValue)
            pendingSingleData = nil
            multiDataBuffer = combined
        } else {
            if fieldValue.count > Self.maxBufferBytes {
                resetBuffers()
                throw .invalidResponse
            }
            pendingSingleData = fieldValue
        }
        return nil
    }

    private func resetBuffers() {
        lineBuffer.removeAll(keepingCapacity: false)
        pendingSingleData = nil
        multiDataBuffer = nil
        sawCR = false
    }

    private func flushCurrentEvent() throws(APIError) -> ImageStreamEvent? {
        let payload: Data
        if let multi = multiDataBuffer {
            multiDataBuffer = nil
            payload = multi
        } else if let single = pendingSingleData {
            pendingSingleData = nil
            payload = single
        } else {
            return nil
        }
        return try Self.decodeEventPayload(payload, finalOnly: finalOnly)
    }

    static func decodeEventPayload(
        _ rawPayload: Data,
        finalOnly: Bool = false
    ) throws(APIError) -> ImageStreamEvent? {
        let trimmed = trimASCIIWhitespace(rawPayload)
        guard !trimmed.isEmpty else {
            return nil
        }
        if trimmed.count == 6,
            trimmed.elementsEqual([0x5B, 0x44, 0x4F, 0x4E, 0x45, 0x5D])
        {
            return nil
        }

        let decoder = JSONDecoder()

        // 当仅关心终帧且原始载荷疑似中间帧时，先轻量解析事件头并直接跳过，避免拷贝多 MB Base64 图像字段
        if finalOnly, containsASCIIBytes(trimmed, needle: intermediateEventMarker) {
            let header: WireSSEEventHeader
            do {
                header = try decoder.decode(WireSSEEventHeader.self, from: trimmed)
            } catch {
                Log.network.notice("SSE 帧头解析失败")
                throw .invalidResponse
            }
            if header.eventType == "intermediate" {
                return nil
            }
        }

        // 单次完整 JSON 解码，消除原本「先解 Header 再解 Frame」对多 MB 载荷的双重解析开销
        let frame: WireSSEFrame
        do {
            frame = try decoder.decode(WireSSEFrame.self, from: trimmed)
        } catch {
            Log.network.notice("SSE 帧解析失败")
            throw .invalidResponse
        }

        if frame.eventType == "error" {
            let code = frame.statusCode ?? 500
            throw APIError.from(
                status: code,
                body: (try? JSONEncoder().encode(["message": frame.message ?? ""])) ?? Data()
            )
        }

        // 跳过未知或无 event_type 的网关保活/心跳/排队帧（如 {"type":"ping"}、{"event_type":"keepalive"}）
        guard let eventType = frame.eventType,
            let kind = ImageStreamEvent.Kind(rawValue: eventType)
        else {
            return nil
        }

        if finalOnly && kind == .intermediate {
            return nil
        }

        guard let rawBase64 = frame.image else {
            if kind == .intermediate {
                return nil
            }
            throw .invalidResponse
        }
        guard let imageData = decodeBase64ImageData(from: rawBase64),
            !imageData.isEmpty
        else {
            throw .invalidResponse
        }

        return ImageStreamEvent(
            kind: kind,
            sampleIndex: frame.sampleIndex ?? 0,
            stepIndex: frame.stepIndex,
            generationID: frame.generationID?.stringValue ?? "",
            sigma: frame.sigma,
            imageData: imageData
        )
    }

    private static let intermediateEventMarker: [UInt8] = Array("\"intermediate\"".utf8)

    private static func containsASCIIBytes(_ haystack: Data, needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard let base = bytes.baseAddress else { return false }
            let first = needle[0]
            let limit = bytes.count - needle.count
            var idx = 0
            while idx <= limit {
                if base[idx] == first {
                    var matched = true
                    for offset in 1..<needle.count where base[idx + offset] != needle[offset] {
                        matched = false
                        break
                    }
                    if matched {
                        return true
                    }
                }
                idx += 1
            }
            return false
        }
    }

    private static func nextLineBreak(in chunk: Data, from offset: Int) -> (offset: Int, isCR: Bool)? {
        chunk.withUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) -> (offset: Int, isCR: Bool)? in
            guard let base = rawBuffer.baseAddress, offset < rawBuffer.count else {
                return nil
            }
            let remaining = rawBuffer.count - offset
            let startPtr = base.advanced(by: offset)
            let lfPtr = memchr(startPtr, 0x0A, remaining).map { UnsafeRawPointer($0) }
            let crSearchLength = lfPtr.map { startPtr.distance(to: $0) } ?? remaining
            if crSearchLength > 0, let crPtr = memchr(startPtr, 0x0D, crSearchLength) {
                return (offset + startPtr.distance(to: UnsafeRawPointer(crPtr)), true)
            }
            if let lfPtr {
                return (offset + startPtr.distance(to: lfPtr), false)
            }
            return nil
        }
    }

    private static func extractDataFieldValue(from slice: Data) -> Data? {
        guard slice.count >= 4 else { return nil }
        let i0 = slice.startIndex
        let i1 = slice.index(after: i0)
        let i2 = slice.index(after: i1)
        let i3 = slice.index(after: i2)
        guard slice[i0] == 0x64,  // 'd'
            slice[i1] == 0x61,  // 'a'
            slice[i2] == 0x74,  // 't'
            slice[i3] == 0x61  // 'a'
        else {
            return nil
        }
        if slice.count == 4 {
            return Data()
        }
        let i4 = slice.index(after: i3)
        guard slice[i4] == 0x3A else {  // ':'
            return nil
        }
        var valueStart = slice.index(after: i4)
        if valueStart < slice.endIndex && slice[valueStart] == 0x20 {
            valueStart = slice.index(after: valueStart)
        }
        return slice[valueStart..<slice.endIndex]
    }

    private static func trimASCIIWhitespace(_ data: Data) -> Data {
        var start = data.startIndex
        var end = data.endIndex
        while start < end && isASCIIWhitespace(data[start]) {
            start = data.index(after: start)
        }
        while end > start {
            let prev = data.index(before: end)
            if isASCIIWhitespace(data[prev]) {
                end = prev
            } else {
                break
            }
        }
        return data[start..<end]
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    private static func hasCaseInsensitiveDataURLPrefix(_ utf8: String.UTF8View.SubSequence) -> Bool {
        guard utf8.count >= 5 else { return false }
        let i0 = utf8.startIndex
        let i1 = utf8.index(after: i0)
        let i2 = utf8.index(after: i1)
        let i3 = utf8.index(after: i2)
        let i4 = utf8.index(after: i3)
        return (utf8[i0] | 0x20) == 0x64
            && (utf8[i1] | 0x20) == 0x61
            && (utf8[i2] | 0x20) == 0x74
            && (utf8[i3] | 0x20) == 0x61
            && utf8[i4] == 0x3A
    }

    private static func decodeBase64ImageData(from rawBase64: String) -> Data? {
        var utf8 = rawBase64.utf8[...]
        while let first = utf8.first, isASCIIWhitespace(first) {
            utf8 = utf8.dropFirst()
        }
        if hasCaseInsensitiveDataURLPrefix(utf8), let commaIndex = utf8.firstIndex(of: 0x2C) {
            utf8 = utf8[utf8.index(after: commaIndex)...]
        }
        guard !utf8.isEmpty else { return nil }

        let decoded: Data?
        if let fastDecoded = utf8.withContiguousStorageIfAvailable({ buffer -> Data? in
            guard let baseAddress = buffer.baseAddress, !buffer.isEmpty else {
                return nil
            }
            let transient = Data(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: baseAddress),
                count: buffer.count,
                deallocator: .none
            )
            return Data(base64Encoded: transient, options: .ignoreUnknownCharacters)
        }) {
            decoded = fastDecoded
        } else {
            decoded = Data(base64Encoded: Data(utf8), options: .ignoreUnknownCharacters)
        }
        return decoded
    }
}

private struct WireSSEEventHeader: Decodable {
    var eventType: String?
    var message: String?
    var statusCode: Int?

    enum CodingKeys: String, CodingKey {
        case eventType = "event_type"
        case message
        case statusCode
    }
}

private struct WireSSEFrame: Decodable {
    enum GenerationID: Decodable {
        case int(Int)
        case string(String)

        var stringValue: String {
            switch self {
            case .int(let value): return String(value)
            case .string(let value): return value
            }
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let intVal = try? container.decode(Int.self) {
                self = .int(intVal)
            } else {
                self = .string(try container.decode(String.self))
            }
        }
    }

    var eventType: String?
    var sampleIndex: Int?
    var stepIndex: Int?
    var generationID: GenerationID?
    var sigma: Double?
    var image: String?
    var message: String?
    var statusCode: Int?

    enum CodingKeys: String, CodingKey {
        case eventType = "event_type"
        case sampleIndex = "samp_ix"
        case stepIndex = "step_ix"
        case generationID = "gen_id"
        case sigma
        case image
        case message
        case statusCode
    }
}
