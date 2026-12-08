import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import NovelCore

struct CooccurrenceDataPackManagerTests {
    private struct FixtureManifestJSON: Decodable {
        var dataVersion: String
        var archiveSize: Int64
        var archiveSHA256: String
        var databaseSize: Int64
        var databaseSHA256: String
    }

    private func loadFixture() throws -> (Data, CooccurrenceDataPackManifest) {
        let gzURL = try #require(
            Bundle.module.url(forResource: "sample_cooccurrence", withExtension: "db.gz")
        )
        let manifestURL = try #require(
            Bundle.module.url(forResource: "sample_cooccurrence_manifest", withExtension: "json")
        )
        let gzData = try Data(contentsOf: gzURL)
        let json = try JSONDecoder().decode(FixtureManifestJSON.self, from: Data(contentsOf: manifestURL))
        let archiveURL = try #require(URL(string: "https://example.com/cooccurrence-v2.db.gz"))
        let manifest = CooccurrenceDataPackManifest(
            dataVersion: json.dataVersion,
            archiveURL: archiveURL,
            archiveSize: json.archiveSize,
            archiveSHA256: json.archiveSHA256,
            databaseFileName: "cooccurrence-v2.db",
            databaseSize: json.databaseSize,
            databaseSHA256: json.databaseSHA256
        )
        return (gzData, manifest)
    }

    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "CooccurrencePackTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test("按需下载完成进度上报、SHA-256 校验、流式解压、不进备份标记、热挂载查询与卸载")
    func fullInstallHotMountAndUninstallLifecycle() async throws {
        let (gzData, manifest) = try loadFixture()
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let http = ChunkedStubHTTPClient(payload: gzData, chunkSize: 128, statusCode: 200)
        let manager = CooccurrenceDataPackManager(manifest: manifest, http: http, directoryURL: tempDir)

        #expect(await manager.currentStatus() == .notInstalled)
        #expect(await manager.activeRepository() == nil)

        let reported = Mutex<[CooccurrenceDataPackStatus]>([])
        let finalStatus = try await manager.install { status in
            reported.withLock { $0.append(status) }
        }

        if case .installed(let bytes, let version) = finalStatus {
            #expect(bytes == manifest.databaseSize)
            #expect(version == manifest.dataVersion)
        } else {
            Issue.record("预期安装成功，实际为 \(String(describing: finalStatus))")
        }

        let snapshots = reported.withLock { $0 }
        #expect(snapshots.contains { if case .downloading = $0 { return true } else { return false } })
        #expect(snapshots.contains(.verifying))

        let values = try tempDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)

        let repo = try #require(await manager.activeRepository())
        let predictions = try await repo.predictRelatedTags(for: ["serafuku"], catalog: nil, limit: 5)
        #expect(predictions.first?.tag == "sailor collar")

        try await manager.uninstall()
        #expect(await manager.currentStatus() == .notInstalled)
        #expect(await manager.activeRepository() == nil)
    }

    @Test("压缩包 SHA-256 不匹配时拒绝安装并清理临时文件")
    func checksumMismatchRejectsInstall() async throws {
        let (gzData, baseManifest) = try loadFixture()
        var badManifest = baseManifest
        badManifest.archiveSHA256 = String(repeating: "0", count: 64)

        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let http = ChunkedStubHTTPClient(payload: gzData, chunkSize: 256, statusCode: 200)
        let manager = CooccurrenceDataPackManager(manifest: badManifest, http: http, directoryURL: tempDir)

        await #expect(throws: CooccurrenceDataPackError.checksumMismatch) {
            try await manager.install(onProgress: nil)
        }
        #expect(await manager.currentStatus() == .failed(.checksumMismatch))
        #expect(await manager.activeRepository() == nil)
    }

    @Test("损坏的 GZIP 或非 SQLite 文件均被拦截")
    func corruptedArchiveRejected() async throws {
        let (_, baseManifest) = try loadFixture()
        let garbage = Data("not-a-gzip-stream".utf8)
        var matchedHashManifest = baseManifest
        matchedHashManifest.archiveSHA256 = DataPackFileHasher.hexString(from: SHA256.hash(data: garbage))

        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let http = ChunkedStubHTTPClient(payload: garbage, chunkSize: 64, statusCode: 200)
        let manager = CooccurrenceDataPackManager(manifest: matchedHashManifest, http: http, directoryURL: tempDir)

        await #expect(throws: CooccurrenceDataPackError.corruptedGzip) {
            try await manager.install(onProgress: nil)
        }
        #expect(await manager.currentStatus() == .failed(.corruptedGzip))
        #expect(await manager.activeRepository() == nil)
    }

    @Test("服务端返回非 2xx 状态码时进入类型化失败状态")
    func httpErrorUpdatesTypedFailedStatus() async throws {
        let (_, manifest) = try loadFixture()
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let http = ChunkedStubHTTPClient(payload: Data(), chunkSize: 64, statusCode: 502)
        let manager = CooccurrenceDataPackManager(manifest: manifest, http: http, directoryURL: tempDir)

        await #expect(throws: CooccurrenceDataPackError.httpFailed(502)) {
            try await manager.install(onProgress: nil)
        }
        #expect(await manager.currentStatus() == .failed(.httpFailed(502)))
        #expect(await manager.activeRepository() == nil)
    }

    @Test("下载中途断开映射为 downloadInterrupted 并清理所有临时文件")
    func interruptedDownloadMapsErrorAndCleansTempFiles() async throws {
        let (gzData, manifest) = try loadFixture()
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let http = FailingMidStreamHTTPClient(prefixPayload: Data(gzData.prefix(256)))
        let manager = CooccurrenceDataPackManager(manifest: manifest, http: http, directoryURL: tempDir)

        await #expect(throws: CooccurrenceDataPackError.downloadInterrupted) {
            try await manager.install(onProgress: nil)
        }
        #expect(await manager.currentStatus() == .failed(.downloadInterrupted))
        let remainingFiles = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
        #expect(remainingFiles.isEmpty)
    }

    @Test("冷挂载走轻量校验，损坏数据包失败后缓存失败状态不重复校验，卸载后重置")
    func lightweightMountAndCorruptedMountFailureCached() async throws {
        let (gzData, manifest) = try loadFixture()
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 先正常安装，再用新 manager 实例验证跨冷启动轻量挂载成功
        let http = ChunkedStubHTTPClient(payload: gzData, chunkSize: 512, statusCode: 200)
        let installer = CooccurrenceDataPackManager(manifest: manifest, http: http, directoryURL: tempDir)
        _ = try await installer.install(onProgress: nil)

        let coldMounted = CooccurrenceDataPackManager(manifest: manifest, http: http, directoryURL: tempDir)
        #expect(await coldMounted.activeRepository() != nil)
        #expect(await coldMounted.mountVerificationCount == 1)
        // 再次获取复用已挂载仓库，不重复校验
        #expect(await coldMounted.activeRepository() != nil)
        #expect(await coldMounted.mountVerificationCount == 1)

        // 破坏已安装文件（长度与文件头均不合法）
        let installedURL = tempDir.appending(path: manifest.databaseFileName, directoryHint: .notDirectory)
        try Data("corrupted-db-content".utf8).write(to: installedURL)

        let corruptedManager = CooccurrenceDataPackManager(manifest: manifest, http: http, directoryURL: tempDir)
        #expect(await corruptedManager.activeRepository() == nil)
        #expect(await corruptedManager.currentStatus() == .notInstalled)
        #expect(await corruptedManager.activeRepository() == nil)
        #expect(await corruptedManager.currentStatus() == .notInstalled)
        // 连续多次查询仅执行 1 次挂载校验
        #expect(await corruptedManager.mountVerificationCount == 1)

        // 卸载后清除损坏文件与失败缓存，重新安装可恢复正常
        try await corruptedManager.uninstall()
        _ = try await corruptedManager.install(onProgress: nil)
        #expect(await corruptedManager.activeRepository() != nil)
    }
}

private struct FailingMidStreamHTTPClient: HTTPClient {
    let prefixPayload: Data

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw URLError(.networkConnectionLost)
    }

    func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Length": "\(prefixPayload.count * 4)"]
            )
        )
        let partial = prefixPayload
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            continuation.yield(partial)
            continuation.finish(throwing: URLError(.networkConnectionLost))
        }
        return (stream, response)
    }
}

private struct ChunkedStubHTTPClient: HTTPClient {
    let payload: Data
    let chunkSize: Int
    let statusCode: Int

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: ["Content-Length": "\(payload.count)"]
            )
        )
        return (payload, response)
    }

    func stream(for request: URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
        let url = try #require(request.url)
        let response = try #require(
            HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: nil,
                headerFields: ["Content-Length": "\(payload.count)"]
            )
        )
        let bytes = payload
        let step = max(1, chunkSize)
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            var offset = 0
            while offset < bytes.count {
                let end = min(offset + step, bytes.count)
                continuation.yield(bytes.subdata(in: offset..<end))
                offset = end
            }
            continuation.finish()
        }
        return (stream, response)
    }
}
