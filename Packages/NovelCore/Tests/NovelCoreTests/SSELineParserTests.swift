import Foundation
import Testing

@testable import NovelCore

struct SSELineParserTests {
    @Test("基于 EventSource.Parser 正确解析拆包后的 SSE 流式 Fixture")
    func parsesChunkedSSEFixture() async throws {
        let url = try #require(Bundle.module.url(forResource: "sse_stream_sample", withExtension: "txt"))
        let fullData = try Data(contentsOf: url)

        let parser = SSELineParser()
        var events: [ImageStreamEvent] = []

        // 模拟跨行、跨帧的不规则网络切片（每次 29 字节）
        var cursor = fullData.startIndex
        while cursor < fullData.endIndex {
            let end = fullData.index(cursor, offsetBy: 29, limitedBy: fullData.endIndex) ?? fullData.endIndex
            events.append(contentsOf: try await parser.append(Data(fullData[cursor..<end])))
            cursor = end
        }
        events.append(contentsOf: try await parser.finish())

        #expect(events.count == 2)
        #expect(events[0].kind == .intermediate)
        #expect(events[0].stepIndex == 4)
        #expect(events[0].generationID == "101")
        #expect(events[0].format == .png)
        #expect(events[1].kind == .final)
        #expect(events[1].isFinal == true)
        #expect(events[1].stepIndex == 28)
    }

    @Test("SSE 错误事件映射为对应 APIError")
    func mapsErrorEventToAPIError() async {
        let parser = SSELineParser()
        let line = Data("data: {\"event_type\":\"error\",\"statusCode\":402,\"message\":\"Not enough Anlas\"}\n\n".utf8)

        await #expect(throws: APIError.insufficientCredits(message: "Not enough Anlas")) {
            _ = try await parser.append(line)
        }
    }

    @Test("大 Base64 终帧跨 CRLF/CR/LF 分片切片与大小写 data URL 前缀正确按字节解码")
    func decodesLargeBase64FinalFrameAndCaseInsensitiveDataURLPrefix() async throws {
        // 构造约 768 KB 的伪 PNG 载荷（Base64 约 1 MB），验证跨分片与大载荷解析
        var largePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        largePNG.append(Data(repeating: 0x5A, count: 768 * 1024))
        let base64Payload = largePNG.base64EncodedString()

        let rawStream =
            "\u{FEFF}: heartbeat comment\r\n"
            + "event: newImage\r\n"
            + "data: {\"event_type\":\"final\",\"samp_ix\":0,\"step_ix\":28,\"gen_id\":9001,\"image\":\"  DATA:IMAGE/PNG;BASE64,\(base64Payload)\"}\r\n"
            + "\r\n"
            + "data: [DONE]\r\n\r\n"
        let bytes = Data(rawStream.utf8)

        let parser = SSELineParser()
        var events: [ImageStreamEvent] = []
        // 刻意选择容易切在 \r 与 \n 之间的步长
        let step = 4093
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            let end = bytes.index(cursor, offsetBy: step, limitedBy: bytes.endIndex) ?? bytes.endIndex
            events.append(contentsOf: try await parser.append(Data(bytes[cursor..<end])))
            cursor = end
        }
        events.append(contentsOf: try await parser.finish())

        #expect(events.count == 1)
        #expect(events[0].kind == .final)
        #expect(events[0].generationID == "9001")
        #expect(events[0].format == .png)
        #expect(events[0].imageData == largePNG)
    }

    @Test("多行 data: 拼接按字节缓冲正确合并为完整 JSON 帧")
    func parsesMultiLineDataFields() async throws {
        let pngBase64 =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="
        let expectedPNG = try #require(Data(base64Encoded: pngBase64))
        let sse = """
            event: newImage
            data: {"event_type":"final",
            data: "samp_ix":2,"step_ix":28,
            data: "gen_id":"multi-1",
            data: "image":"data:image/png;base64,\(pngBase64)"}

            """

        let parser = SSELineParser()
        var events = try await parser.append(Data(sse.utf8))
        events.append(contentsOf: try await parser.finish())

        #expect(events.count == 1)
        #expect(events[0].kind == .final)
        #expect(events[0].sampleIndex == 2)
        #expect(events[0].generationID == "multi-1")
        #expect(events[0].imageData == expectedPNG)
    }

    @Test("finalOnly 模式跳过中间帧的 Base64 解码，仅输出终帧且仍抛出 error 帧")
    func finalOnlySkipsIntermediateAndStillThrowsErrors() async throws {
        let pngBase64 =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="
        let expectedPNG = try #require(Data(base64Encoded: pngBase64))

        // 中间帧故意放入非合法 Base64，若未跳过解码会抛 invalidResponse
        let stream = """
            data: {"event_type":"intermediate","samp_ix":0,"step_ix":1,"gen_id":"g1","image":"!!!not-decoded-in-finalOnly!!!"}

            data: {"event_type":"intermediate","samp_ix":0,"step_ix":14,"gen_id":"g1","image":"@@@also-skipped@@@"}

            data: {"event_type":"final","samp_ix":0,"step_ix":28,"gen_id":"g1","image":"\(pngBase64)"}

            """

        let parser = SSELineParser(finalOnly: true)
        var events = try await parser.append(Data(stream.utf8))
        events.append(contentsOf: try await parser.finish())

        #expect(events.count == 1)
        #expect(events[0].kind == .final)
        #expect(events[0].imageData == expectedPNG)

        let errorParser = SSELineParser(finalOnly: true)
        let errorPayload = Data(
            "data: {\"event_type\":\"error\",\"statusCode\":402,\"message\":\"Out of Anlas\"}\n\n".utf8
        )
        await #expect(throws: APIError.insufficientCredits(message: "Out of Anlas")) {
            _ = try await errorParser.append(errorPayload)
        }
    }

    @Test("SSE 解析器自动跳过未知保活/心跳帧与无图中间帧，不中断最终出图")
    func skipsHeartbeatAndUnknownEventsWithoutAbortingStream() async throws {
        let pngBase64 =
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="
        let expectedPNG = try #require(Data(base64Encoded: pngBase64))

        let stream = """
            data: {"type":"ping"}

            data: {"event_type":"keepalive","ts":1700000000}

            data: {"event_type":"intermediate","samp_ix":0,"step_ix":2}

            data: {"event_type":"final","samp_ix":0,"step_ix":28,"gen_id":"g-hb","image":"\(pngBase64)"}

            """
        let parser = SSELineParser()
        var events = try await parser.append(Data(stream.utf8))
        events.append(contentsOf: try await parser.finish())

        #expect(events.count == 1)
        #expect(events[0].kind == .final)
        #expect(events[0].imageData == expectedPNG)
    }
}
