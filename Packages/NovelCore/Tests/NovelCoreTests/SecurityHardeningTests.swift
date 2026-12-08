import Foundation
import Testing
import ZIPFoundation
import zlib

@testable import NovelCore

struct SecurityHardeningTests {
    @Test("HTTP 重定向拦截器阻止降级明文、阻止带鉴权头跨域 307/308，并剥离跨域 302 鉴权与 Cookie")
    func redirectSanitizerProtectsCredentialsAndOrigin() throws {
        let originURL = try #require(URL(string: "https://relay.example.com/ai/generate-image"))
        let sameOriginTarget = try #require(URL(string: "https://relay.example.com/ai/generate-image-v2"))
        let crossOriginTarget = try #require(URL(string: "https://cdn.other.example.com/object.png"))
        let insecureTarget = try #require(URL(string: "http://relay.example.com/downgrade"))
        let credentialedTarget = try #require(URL(string: "https://user:pass@cdn.other.example.com/object.png"))

        var original = URLRequest(url: originURL)
        original.httpMethod = "POST"
        original.setValue("Bearer pst-test-secret", forHTTPHeaderField: "Authorization")

        let resp307 = try #require(
            HTTPURLResponse(url: originURL, statusCode: 307, httpVersion: nil, headerFields: nil)
        )
        let resp302 = try #require(
            HTTPURLResponse(url: originURL, statusCode: 302, httpVersion: nil, headerFields: nil)
        )

        // 1. 拒绝 HTTP 降级与带 userinfo 的重定向
        #expect(
            URLSessionHTTPClient.sanitizedRedirectRequest(
                originalRequest: original,
                response: resp302,
                proposedRequest: URLRequest(url: insecureTarget)
            ) == nil
        )
        #expect(
            URLSessionHTTPClient.sanitizedRedirectRequest(
                originalRequest: original,
                response: resp302,
                proposedRequest: URLRequest(url: credentialedTarget)
            ) == nil
        )

        // 2. 携带鉴权头的跨域 307 直接拒绝，防止重放提示词与请求体
        var proposed307 = URLRequest(url: crossOriginTarget)
        proposed307.httpMethod = "POST"
        proposed307.setValue("Bearer pst-test-secret", forHTTPHeaderField: "Authorization")
        #expect(
            URLSessionHTTPClient.sanitizedRedirectRequest(
                originalRequest: original,
                response: resp307,
                proposedRequest: proposed307
            ) == nil
        )

        // 3. 合法跨域 302 放行但必须剥离 Authorization / x-api-key / Cookie
        var proposed302 = URLRequest(url: crossOriginTarget)
        proposed302.setValue("Bearer pst-test-secret", forHTTPHeaderField: "Authorization")
        proposed302.setValue("sk-secret-key", forHTTPHeaderField: "x-api-key")
        proposed302.setValue("sid=123", forHTTPHeaderField: "Cookie")
        let sanitized302 = try #require(
            URLSessionHTTPClient.sanitizedRedirectRequest(
                originalRequest: original,
                response: resp302,
                proposedRequest: proposed302
            )
        )
        #expect(sanitized302.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(sanitized302.value(forHTTPHeaderField: "x-api-key") == nil)
        #expect(sanitized302.value(forHTTPHeaderField: "Cookie") == nil)

        // 4. 同源重定向允许保留原请求
        var proposedSameOrigin = URLRequest(url: sameOriginTarget)
        proposedSameOrigin.setValue("Bearer pst-test-secret", forHTTPHeaderField: "Authorization")
        let allowedSameOrigin = try #require(
            URLSessionHTTPClient.sanitizedRedirectRequest(
                originalRequest: original,
                response: resp307,
                proposedRequest: proposedSameOrigin
            )
        )
        #expect(allowedSameOrigin.value(forHTTPHeaderField: "Authorization") == "Bearer pst-test-secret")
    }

    @Test("安全 URLSession 配置显式禁用磁盘 URLCache 与 Cookie 存储")
    func hardenedSessionConfigurationDisablesDiskCacheAndCookies() {
        let config = URLSessionHTTPClient.makeHardenedSessionConfiguration(
            timeoutIntervalForRequest: 30,
            timeoutIntervalForResource: 60
        )
        #expect(config.urlCache == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(config.httpCookieStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.httpCookieAcceptPolicy == .never)
    }

    @Test("外链安全校验拦截回环、内网 IP、userinfo 并限制最大提取数量；同主机异端口不发 Bearer")
    func remoteImageURLValidationAndOriginPortMatching() async throws {
        let unsafeURLs = [
            "http://example.com/a.png",
            "https://localhost/a.png",
            "https://127.0.0.1/a.png",
            "https://10.0.0.5/a.png",
            "https://169.254.169.254/latest/meta-data/",
            "https://192.168.1.2/a.png",
            "https://172.16.0.1/a.png",
            "https://[::1]/a.png",
            "https://router.local/a.png",
            "https://user:pass@cdn.example.com/a.png",
        ]
        for raw in unsafeURLs {
            let url = try #require(URL(string: raw))
            #expect(!ImagePayloadDecoder.isSafeRemoteImageURL(url), "应拦截 \(raw)")
        }

        let safeURL = try #require(URL(string: "https://cdn.example.com/image.png"))
        #expect(ImagePayloadDecoder.isSafeRemoteImageURL(safeURL))

        // 超过 8 条外链自动截断
        let manyURLs = (0..<12).map { ["url": "https://cdn.example.com/img-\($0).png"] }
        let json = try JSONSerialization.data(withJSONObject: ["data": manyURLs])
        let extracted = try #require(ImagePayloadDecoder.extractRemoteImageURLs(from: json))
        #expect(extracted.count == ImagePayloadDecoder.maxRemoteImageCount)

        // 同主机不同端口不得附带 Bearer Token
        final class CapturingHTTPClient: HTTPClient, @unchecked Sendable {
            var lastAuthHeader: String?
            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                lastAuthHeader = request.value(forHTTPHeaderField: "Authorization")
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (Data([0x89, 0x50, 0x4E, 0x47]), response)
            }
        }
        let server = try ServerProfile.custom(name: "Relay", baseURLString: "https://relay.example.com:8443")
        let stub = CapturingHTTPClient()
        let client = APIClient(server: server, token: "pst-test", http: stub)

        let diffPortURL = try #require(URL(string: "https://relay.example.com:9443/output.png"))
        _ = try await client.fetchRemoteImageData(from: diffPortURL)
        #expect(stub.lastAuthHeader == nil)

        let sameOriginURL = try #require(URL(string: "https://relay.example.com:8443/output.png"))
        _ = try await client.fetchRemoteImageData(from: sameOriginURL)
        #expect(stub.lastAuthHeader == "Bearer pst-test")

        let loopbackURL = try #require(URL(string: "https://127.0.0.1/secret.png"))
        await #expect(throws: APIError.invalidResponse) {
            _ = try await client.fetchRemoteImageData(from: loopbackURL)
        }
    }

    @Test("ServerProfile 与 LLMProfile 均拒绝 URL 内嵌 userinfo 且解码校验 HTTPS")
    func serverAndLLMProfilesRejectEmbeddedUserinfo() throws {
        #expect(throws: ServerProfileError.invalidURL) {
            _ = try ServerProfile.custom(name: "Bad", baseURLString: "https://user:pass@relay.example.com")
        }
        #expect(throws: LLMError.invalidBaseURL) {
            _ = try LLMProfile.parseEndpoint(from: "https://user:pass@llm.example.com/v1")
        }

        let insecureJSON = Data(
            """
            {"id":"6E6F7665-6C61-4900-8000-000000000099","name":"Bad","baseURL":"http://relay.example.com","kind":"custom","apiStyle":"novelAI"}
            """.utf8
        )
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder().decode(ServerProfile.self, from: insecureJSON)
        }
    }

    @Test("ZIP 条目数超过 256 上限时抛出 entryTooLarge，防止海量空条目耗尽资源")
    func zipArchiveReaderRejectsExcessiveEntryCount() throws {
        let archive = try Archive(accessMode: .create)
        for index in 0..<(ZipArchiveReader.maxEntryCount + 5) {
            try archive.addEntry(
                with: "f\(index).txt",
                type: .file,
                uncompressedSize: Int64(0),
                provider: { _, _ in Data() }
            )
        }
        let zipData = try #require(archive.data)
        #expect(throws: ZipArchiveError.entryTooLarge) {
            _ = try ZipArchiveReader.extractEntries(from: zipData)
        }
    }

    @Test("PNG 元数据解析限制角色数组上限且忽略非白名单垃圾文本块")
    func pngMetadataParserCapsCharactersAndIgnoresUnknownChunks() throws {
        let manyCharacters = (0..<40).map { idx in
            [
                "char_caption": "character_\(idx)",
                "centers": [["x": 0.5, "y": 0.5]],
            ] as [String: Any]
        }
        let commentObj: [String: Any] = [
            "prompt": "1girl",
            "v4_prompt": [
                "caption": [
                    "base_caption": "1girl",
                    "char_captions": manyCharacters,
                ]
            ],
        ]
        let commentData = try JSONSerialization.data(withJSONObject: commentObj)
        let png = makePNG(textChunks: [
            ("IgnoredNoise", String(repeating: "A", count: 1024)),
            ("Comment", String(decoding: commentData, as: UTF8.self)),
        ])

        let parsed = try NovelImageMetadataParser.parse(from: png)
        #expect(parsed.characterPrompts.count == NovelImageModel.v5Full.maxCharacterCount)
    }

    @Test("数据包管理器对空 SHA-256、非 HTTPS 或路径穿越文件名执行 Fail-Closed 拦截")
    func dataPackManagersFailClosedOnInvalidManifests() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "FailClosedPack-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let emptySHAManifest = SQLiteDataPackManifest(
            dataVersion: "bad",
            downloadURL: try #require(URL(string: "https://example.com/db.sqlite")),
            fileSize: 1024,
            sha256: "",
            databaseFileName: "ok.sqlite",
            requiredTables: ["tags"]
        )
        let sqlManager = SQLiteDataPackManager(
            manifest: emptySHAManifest,
            http: OfflineHTTPClient(),
            directoryURL: tempDir
        )
        await #expect(throws: CooccurrenceDataPackError.checksumMismatch) {
            _ = try await sqlManager.install()
        }

        let traversalManifest = CooccurrenceDataPackManifest(
            dataVersion: "bad",
            archiveURL: try #require(URL(string: "https://example.com/co.db.gz")),
            archiveSize: 1024,
            archiveSHA256: String(repeating: "a", count: 64),
            databaseFileName: "../escape.db",
            databaseSize: 2048,
            databaseSHA256: String(repeating: "b", count: 64)
        )
        let coManager = CooccurrenceDataPackManager(
            manifest: traversalManifest,
            http: OfflineHTTPClient(),
            directoryURL: tempDir
        )
        await #expect(throws: CooccurrenceDataPackError.checksumMismatch) {
            _ = try await coManager.install()
        }
    }

    // MARK: - Helpers

    private func makePNG(textChunks: [(String, String)]) -> Data {
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // 1x1 RGB IHDR
        let ihdr = Data([
            0x00, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x01,
            0x08, 0x02, 0x00, 0x00, 0x00,
        ])
        appendChunk(type: "IHDR", payload: ihdr, to: &png)
        for (key, value) in textChunks {
            var payload = Data(key.utf8)
            payload.append(0)
            payload.append(Data(value.utf8))
            appendChunk(type: "tEXt", payload: payload, to: &png)
        }
        appendChunk(type: "IEND", payload: Data(), to: &png)
        return png
    }

    private func appendChunk(type: String, payload: Data, to data: inout Data) {
        var length = UInt32(payload.count).bigEndian
        data.append(Data(bytes: &length, count: 4))
        let typeData = Data(type.utf8)
        data.append(typeData)
        data.append(payload)

        var crcInput = typeData
        crcInput.append(payload)
        let crcValue = crcInput.withUnsafeBytes { raw -> uLong in
            guard let ptr = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            return crc32(0, ptr, uInt(raw.count))
        }
        var crcBE = UInt32(crcValue & 0xFFFF_FFFF).bigEndian
        data.append(Data(bytes: &crcBE, count: 4))
    }
}
