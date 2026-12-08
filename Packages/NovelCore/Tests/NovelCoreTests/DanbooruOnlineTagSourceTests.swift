import CryptoKit
import Foundation
import GRDB
import Synchronization
import Testing

@testable import NovelCore

struct DanbooruOnlineTagSourceTests {
    @Test("Danbooru /tags.json 对 2 字符走前缀、3+ 字符走词中子串匹配，并命中内存与磁盘缓存")
    func tagSearchPatternAndCaching() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "DanbooruOnlineTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stub = RecordingDanbooruHTTPClient(
            responses: [
                Data(
                    """
                    [
                      {"name": "twintails", "category": 0, "post_count": 1450000, "is_deprecated": false},
                      {"name": "ponytail", "category": 0, "post_count": 1180000, "is_deprecated": false},
                      {"name": "old_tag", "category": 0, "post_count": 999, "is_deprecated": true}
                    ]
                    """.utf8
                ),
                Data(
                    """
                    [
                      {"name": "wlop", "category": 1, "post_count": 24000, "is_deprecated": false}
                    ]
                    """.utf8
                ),
            ]
        )

        let source = DanbooruOnlineTagSource(
            http: stub,
            cacheDatabaseURL: tempDir.appending(path: "cache.sqlite")
        )

        let first = await source.searchTags(query: "tail", category: nil, limit: 10)
        #expect(first.map(\.tag) == ["twintails", "ponytail"])
        #expect(first.allSatisfy { $0.source == .remoteDanbooru })
        #expect(stub.recordedRequests.count == 1)
        let firstURL = try #require(stub.recordedRequests.first?.url?.absoluteString)
        #expect(firstURL.contains("search%5Bname_matches%5D=*tail*"))

        // 二次同查询命中缓存，不重复发网络请求
        let cached = await source.searchTags(query: "tail", category: nil, limit: 10)
        #expect(cached == first)
        #expect(stub.recordedRequests.count == 1)

        // 2 字符 + artist: 前缀走前缀模式并透传 category=1，结果保留 artist: 前缀
        let artistResults = await source.searchTags(query: "artist:wl", category: nil, limit: 10)
        #expect(artistResults.first?.tag == "artist:wlop")
        let secondURL = try #require(stub.recordedRequests.last?.url?.absoluteString)
        #expect(secondURL.contains("search%5Bname_matches%5D=wl*"))
        #expect(secondURL.contains("search%5Bcategory%5D=1"))
    }

    @Test("Danbooru /related_tag.json 解析 Jaccard 相关标签，连续失败 3 次触发熔断")
    func relatedTagsAndCircuitBreaker() async {
        let stub = RecordingDanbooruHTTPClient(
            responses: [
                Data(
                    """
                    {
                      "related_tags": [
                        {"tag": {"name": "elf_ears", "category": 0, "post_count": 40000, "is_deprecated": false}, "jaccard": 0.42},
                        {"tag": {"name": "white_hair", "category": 0, "post_count": 1200000, "is_deprecated": false}, "jaccard": 0.31}
                      ]
                    }
                    """.utf8
                )
            ],
            defaultStatusCode: 500
        )

        let source = DanbooruOnlineTagSource(http: stub, cacheDatabaseURL: nil)

        let related = await source.relatedTags(for: "frieren", limit: 10)
        #expect(related.map(\.tag) == ["elf ears", "white hair"])
        #expect(related.first?.source == .cooccurrencePrediction)
        #expect(related.first?.confidence == 0.42)

        // 后续 3 次失败后熔断，第 4 次不再发起请求
        _ = await source.relatedTags(for: "fail_one", limit: 5)
        _ = await source.relatedTags(for: "fail_two", limit: 5)
        _ = await source.relatedTags(for: "fail_three", limit: 5)
        let countBeforeBreaker = stub.recordedRequests.count
        let blocked = await source.relatedTags(for: "fail_four", limit: 5)
        #expect(blocked.isEmpty)
        #expect(stub.recordedRequests.count == countBeforeBreaker)
    }

    @Test("SQLiteDataPackManager 完成下载、SHA-256 校验、热挂载与卸载，并拦截校验失败文件")
    func sqliteDataPackInstallVerifyAndUninstall() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "SQLitePackTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 生成合法微型 SQLite 文件
        let sourceDBURL = tempDir.appending(path: "source.sqlite")
        let queue = try DatabaseQueue(path: sourceDBURL.path)
        try await queue.write { db in
            try db.execute(sql: "CREATE TABLE tags (name TEXT PRIMARY KEY, cn_name TEXT)")
            try db.execute(sql: "INSERT INTO tags VALUES ('1girl', '单人女性')")
        }
        let dbBytes = try Data(contentsOf: sourceDBURL)
        let hexChars: [Character] = [
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
        ]
        let shaHex = SHA256.hash(data: dbBytes)
            .map { byte in "\(hexChars[Int(byte >> 4)])\(hexChars[Int(byte & 0x0F)])" }
            .joined()

        let manifest = SQLiteDataPackManifest(
            dataVersion: "test-v1",
            downloadURL: try #require(URL(string: "https://example.com/tag.sqlite")),
            fileSize: Int64(dbBytes.count),
            sha256: shaHex,
            databaseFileName: "installed.sqlite",
            requiredTables: ["tags"]
        )

        let http = RecordingDanbooruHTTPClient(responses: [dbBytes])
        let installDir = tempDir.appending(path: "packs", directoryHint: .isDirectory)
        let manager = SQLiteDataPackManager(manifest: manifest, http: http, directoryURL: installDir)

        #expect(await manager.currentStatus() == .notInstalled)
        let installed = try await manager.install()
        #expect(installed.isInstalled)
        #expect(await manager.activeDatabaseURL() != nil)

        try await manager.uninstall()
        #expect(await manager.currentStatus() == .notInstalled)
        #expect(await manager.activeDatabaseURL() == nil)

        // 校验 SHA-256 不匹配拦截
        let badHTTP = RecordingDanbooruHTTPClient(responses: [Data("not-a-sqlite-file".utf8)])
        let badManager = SQLiteDataPackManager(manifest: manifest, http: badHTTP, directoryURL: installDir)
        await #expect(throws: CooccurrenceDataPackError.checksumMismatch) {
            try await badManager.install()
        }
        #expect(await badManager.currentStatus() == .failed(.checksumMismatch))
        let leftoverAfterBadChecksum = (try? FileManager.default.contentsOfDirectory(atPath: installDir.path)) ?? []
        #expect(leftoverAfterBadChecksum.isEmpty)
    }

    @Test("SQLiteDataPackManager 冷挂载校验文件头/大小/必需表，损坏包失败后不重复校验，中断下载清理临时文件")
    func sqliteDataPackLightweightMountFailureCachingAndInterruptedCleanup() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "SQLitePackMountTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceDBURL = tempDir.appending(path: "source.sqlite")
        let queue = try DatabaseQueue(path: sourceDBURL.path)
        try await queue.write { db in
            try db.execute(sql: "CREATE TABLE tags (name TEXT PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO tags VALUES ('solo')")
        }
        let dbBytes = try Data(contentsOf: sourceDBURL)
        let shaHex = DataPackFileHasher.hexString(from: SHA256.hash(data: dbBytes))

        let manifest = SQLiteDataPackManifest(
            dataVersion: "test-v2",
            downloadURL: try #require(URL(string: "https://example.com/catalog.sqlite")),
            fileSize: Int64(dbBytes.count),
            sha256: shaHex,
            databaseFileName: "catalog.sqlite",
            requiredTables: ["tags"]
        )

        let installDir = tempDir.appending(path: "packs", directoryHint: .isDirectory)

        // 1. 下载中途失败：映射 downloadInterrupted 且不残留临时文件
        let interruptedHTTP = InterruptedDownloadHTTPClient(partialBytes: Data(dbBytes.prefix(128)))
        let interruptedManager = SQLiteDataPackManager(
            manifest: manifest,
            http: interruptedHTTP,
            directoryURL: installDir
        )
        await #expect(throws: CooccurrenceDataPackError.downloadInterrupted) {
            try await interruptedManager.install()
        }
        let filesAfterInterrupt = (try? FileManager.default.contentsOfDirectory(atPath: installDir.path)) ?? []
        #expect(filesAfterInterrupt.isEmpty)

        // 2. 写入损坏文件（尺寸不匹配）：多次查询仅触发 1 次挂载校验
        let installedURL = installDir.appending(path: manifest.databaseFileName, directoryHint: .notDirectory)
        try Data("bad-sqlite-header".utf8).write(to: installedURL)

        let okHTTP = RecordingDanbooruHTTPClient(responses: [dbBytes])
        let mountManager = SQLiteDataPackManager(manifest: manifest, http: okHTTP, directoryURL: installDir)
        #expect(await mountManager.activeDatabaseURL() == nil)
        #expect(await mountManager.currentStatus() == .notInstalled)
        #expect(await mountManager.activeDatabaseURL() == nil)
        #expect(await mountManager.mountVerificationCount == 1)

        // 3. 重新安装覆盖损坏文件后，新实例冷启动轻量挂载成功
        _ = try await mountManager.install()
        let coldManager = SQLiteDataPackManager(manifest: manifest, http: okHTTP, directoryURL: installDir)
        #expect(await coldManager.activeDatabaseURL() == installedURL)
        #expect(await coldManager.mountVerificationCount == 1)
    }

    @Test("URLSessionHTTPClient.download 使用原生下载落盘并持续上报进度")
    func urlSessionHTTPClientDownloadsToDiskWithProgress() async throws {
        let payload = Data(repeating: 0xAB, count: 128 * 1024)
        DownloadStubURLProtocol.setPayload(payload)
        defer { DownloadStubURLProtocol.setPayload(nil) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadStubURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = URLSessionHTTPClient(session: session)

        let progressSamples = Mutex<[(Int64, Int64)]>([])
        let request = URLRequest(url: try #require(URL(string: "https://download-test.local/pack.bin")))
        let (fileURL, response) = try await client.download(for: request) { received, expected in
            progressSamples.withLock { $0.append((received, expected)) }
        }
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect(response.statusCode == 200)
        let downloaded = try Data(contentsOf: fileURL)
        #expect(downloaded == payload)
        let samples = progressSamples.withLock { $0 }
        #expect(!samples.isEmpty)
        #expect(samples.last?.0 == Int64(payload.count))
    }
}

private struct InterruptedDownloadHTTPClient: HTTPClient {
    let partialBytes: Data

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.networkConnectionLost)
    }

    func download(
        for request: URLRequest,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (URL, HTTPURLResponse) {
        onProgress?(Int64(partialBytes.count), Int64(partialBytes.count * 4))
        throw URLError(.networkConnectionLost)
    }
}

private final class DownloadStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let payloadBox = Mutex<Data?>(nil)

    static func setPayload(_ data: Data?) {
        payloadBox.withLock { $0 = data }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host() == "download-test.local"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let client, let url = request.url, let payload = Self.payloadBox.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        guard
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )
        else {
            client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunkSize = 16_384
        var offset = 0
        while offset < payload.count {
            let end = min(offset + chunkSize, payload.count)
            client.urlProtocol(self, didLoad: payload.subdata(in: offset..<end))
            offset = end
        }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class RecordingDanbooruHTTPClient: HTTPClient, Sendable {
    private let state: Mutex<State>

    private struct State: Sendable {
        var remainingResponses: [Data]
        var defaultStatusCode: Int
        var requests: [URLRequest] = []
    }

    init(responses: [Data], defaultStatusCode: Int = 200) {
        self.state = Mutex(State(remainingResponses: responses, defaultStatusCode: defaultStatusCode))
    }

    var recordedRequests: [URLRequest] {
        state.withLock(\.requests)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (payload, statusCode): (Data, Int) = state.withLock { current in
            current.requests.append(request)
            if !current.remainingResponses.isEmpty {
                return (current.remainingResponses.removeFirst(), 200)
            }
            return (Data(), current.defaultStatusCode)
        }
        let url = request.url ?? ServerProfile.official.baseURL
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )
        guard let response else { throw APIError.invalidResponse }
        return (payload, response)
    }
}
