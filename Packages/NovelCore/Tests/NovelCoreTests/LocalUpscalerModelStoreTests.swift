import CryptoKit
import Foundation
import Synchronization
import Testing
import ZIPFoundation

@testable import NovelCore

@Suite("LocalUpscalerModelStore")
struct LocalUpscalerModelStoreTests {
    @Test("模型清单覆盖所有模式与倍率且计算单元符合实测避坑规则")
    func catalogCoversAllPresetsAndComputeUnits() {
        #expect(LocalUpscalerModelCatalog.allSpecs.count == LocalUpscalerModelID.allCases.count)
        for preset in LocalUpscalePreset.allCases {
            for scale in LocalUpscaleScale.allCases {
                let id = preset.resolvedModelID(for: scale)
                let spec = LocalUpscalerModelCatalog.spec(for: id)
                #expect(spec.id == id)
                #expect(spec.tileSize == 256)
                #expect(spec.sha256.count == 64)
            }
        }
        // RealPLKSR 系列必须限定 Metal GPU，避免 ANE FP16 数值溢出
        #expect(LocalUpscalerModelCatalog.spec(for: .ultraSharpV2Lite4x).computeUnits == .cpuAndGPU)
        #expect(LocalUpscalerModelCatalog.spec(for: .nomosWebPhotoRealPLKSR4x).computeUnits == .cpuAndGPU)
        // SPAN / RCAN / FBCNN 允许使用 ANE
        #expect(LocalUpscalerModelCatalog.spec(for: .hfa2kSpan2x).computeUnits == .all)
        #expect(LocalUpscalerModelCatalog.spec(for: .animeSharpV4Fast2x).computeUnits == .all)
        #expect(LocalUpscalerModelCatalog.spec(for: .fbcnnDenoise1x).computeUnits == .all)
    }

    @Test("requiredSpecs 仅在开启降噪时前置 FBCNN 模型")
    func requiredSpecsRespectsDenoiseLevel() {
        let withoutDenoise = LocalUpscalerModelCatalog.requiredSpecs(
            preset: .animeQuality,
            scale: .x2,
            denoiseLevel: .off
        )
        #expect(withoutDenoise.map(\.id) == [.animeSharpV4Fast2x])

        let withDenoise = LocalUpscalerModelCatalog.requiredSpecs(
            preset: .photoQuality,
            scale: .x4,
            denoiseLevel: .medium
        )
        #expect(withDenoise.map(\.id) == [.fbcnnDenoise1x, .nomosWebPhotoRealPLKSR4x])
    }

    @Test("正常下载 ZIP、校验 SHA-256、解包原子安装并支持删除释放空间")
    func installVerifyAndRemoveLifecycle() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "upscaler-store-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let packageName = "2x-HFA2k-SPAN_256.mlpackage"
        let zipData = try makeSampleMLPackageZip(packageDirectoryName: packageName)
        let sha256 = sha256Hex(zipData)
        let spec = makeTestSpec(
            id: .hfa2kSpan2x,
            packageDirectoryName: packageName,
            archiveSizeBytes: Int64(zipData.count),
            sha256: sha256
        )

        let store = LocalUpscalerModelStore(
            specs: [spec],
            http: StaticDataHTTPClient(payload: zipData, statusCode: 200),
            rootDirectoryURL: tempRoot
        )

        #expect(await store.status(for: .hfa2kSpan2x) == .notInstalled)
        let installed = try await store.install(.hfa2kSpan2x)
        #expect(installed.isInstalled)

        let installedURL = await store.installedPackageURL(for: .hfa2kSpan2x)
        #expect(installedURL != nil)
        #expect(await store.totalInstalledBytes() > 0)

        try await store.remove(.hfa2kSpan2x)
        #expect(await store.status(for: .hfa2kSpan2x) == .notInstalled)
        #expect(await store.installedPackageURL(for: .hfa2kSpan2x) == nil)
        #expect(await store.totalInstalledBytes() == 0)
    }

    @Test("SHA-256 不匹配时拒绝安装并回滚清理临时文件")
    func checksumMismatchFailsCleanly() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "upscaler-checksum-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let packageName = "2x-HFA2k-SPAN_256.mlpackage"
        let zipData = try makeSampleMLPackageZip(packageDirectoryName: packageName)
        let wrongHash = String(repeating: "0", count: 64)
        let spec = makeTestSpec(
            id: .hfa2kSpan2x,
            packageDirectoryName: packageName,
            archiveSizeBytes: Int64(zipData.count),
            sha256: wrongHash
        )

        let store = LocalUpscalerModelStore(
            specs: [spec],
            http: StaticDataHTTPClient(payload: zipData, statusCode: 200),
            rootDirectoryURL: tempRoot
        )

        do {
            _ = try await store.install(.hfa2kSpan2x)
            Issue.record("预期 checksumMismatch 错误")
        } catch let error {
            #expect(error == .checksumMismatch)
        }
        #expect(await store.installedPackageURL(for: .hfa2kSpan2x) == nil)
    }

    @Test("ZIP 含路径穿越条目时被安全拦截")
    func zipSlipIsRejected() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "upscaler-zipslip-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let archive = try Archive(accessMode: .create)
        let evilData = Data("evil".utf8)
        try archive.addEntry(
            with: "../escape.txt",
            type: .file,
            uncompressedSize: Int64(evilData.count),
            provider: { position, size in
                evilData[Int(position)..<Int(position) + size]
            }
        )
        let zipData = archive.data ?? Data()
        let spec = makeTestSpec(
            id: .hfa2kSpan2x,
            packageDirectoryName: "2x-HFA2k-SPAN_256.mlpackage",
            archiveSizeBytes: Int64(zipData.count),
            sha256: sha256Hex(zipData)
        )

        let store = LocalUpscalerModelStore(
            specs: [spec],
            http: StaticDataHTTPClient(payload: zipData, statusCode: 200),
            rootDirectoryURL: tempRoot
        )

        do {
            _ = try await store.install(.hfa2kSpan2x)
            Issue.record("预期 invalidArchive 错误")
        } catch let error {
            #expect(error == .invalidArchive)
        }
        #expect(!FileManager.default.fileExists(atPath: tempRoot.appending(path: "escape.txt").path))
    }

    @Test("并发复用下载向第二调用方多播实时进度，且全部调用方取消时取消底层下载任务")
    func concurrentInstallMulticastsProgressAndPropagatesCancellation() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "upscaler-cancel-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let packageName = "2x-HFA2k-SPAN_256.mlpackage"
        let zipData = try makeSampleMLPackageZip(packageDirectoryName: packageName)
        let spec = makeTestSpec(
            id: .hfa2kSpan2x,
            packageDirectoryName: packageName,
            archiveSizeBytes: Int64(zipData.count),
            sha256: sha256Hex(zipData)
        )

        let http = ControlledDownloadHTTPClient(payload: zipData)
        let store = LocalUpscalerModelStore(
            specs: [spec],
            http: http,
            rootDirectoryURL: tempRoot
        )

        let firstProgress = Mutex<[LocalUpscalerModelStatus]>([])
        let secondProgress = Mutex<[LocalUpscalerModelStatus]>([])

        let taskA = Task {
            try await store.install(.hfa2kSpan2x) { status in
                firstProgress.withLock { $0.append(status) }
            }
        }
        for _ in 0..<80 {
            if http.hasStarted { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(http.hasStarted)

        // 第二调用方接入同一进行中的下载：应立即收到当前状态并接收后续进度多播
        let taskB = Task {
            try await store.install(.hfa2kSpan2x) { status in
                secondProgress.withLock { $0.append(status) }
            }
        }
        for _ in 0..<50 {
            if !secondProgress.withLock({ $0 }).isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        http.emitProgress(received: 50, expected: 100)
        try await Task.sleep(for: .milliseconds(20))

        let receivedByB = secondProgress.withLock { $0 }
        #expect(
            receivedByB.contains { status in
                if case .downloading(let progress, _, _) = status {
                    return progress >= 0.49
                }
                return false
            }
        )

        // 取消 B 时 A 仍在等待，底层下载不应被取消
        taskB.cancel()
        _ = await taskB.result
        try await Task.sleep(for: .milliseconds(30))
        #expect(!http.wasCancelled)

        // 最后一个等待者 A 取消时，必须向底层非结构化下载 Task 传播取消
        taskA.cancel()
        _ = await taskA.result
        for _ in 0..<80 {
            if http.wasCancelled { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(http.wasCancelled)
        #expect(await store.status(for: .hfa2kSpan2x) == .notInstalled)
    }

    // MARK: - Helpers

    private func makeTestSpec(
        id: LocalUpscalerModelID,
        packageDirectoryName: String,
        archiveSizeBytes: Int64,
        sha256: String
    ) -> LocalUpscalerModelSpec {
        // swift-format-ignore: NeverForceUnwrap
        let url = URL(string: "https://example.com/\(packageDirectoryName).zip")!
        return LocalUpscalerModelSpec(
            id: id,
            archiveFileName: "\(packageDirectoryName).zip",
            packageDirectoryName: packageDirectoryName,
            downloadURL: url,
            nativeScale: 2,
            tileSize: 256,
            contextPad: 16,
            computeUnits: .all,
            archiveSizeBytes: archiveSizeBytes,
            sha256: sha256,
            author: "Tester",
            licenseName: "MIT",
            sourceURL: url
        )
    }

    private func makeSampleMLPackageZip(packageDirectoryName: String) throws -> Data {
        let archive = try Archive(accessMode: .create)
        let manifest = Data("{\"fileFormatVersion\":\"1.0.0\"}".utf8)
        let weights = Data(repeating: 0xAB, count: 128)
        try archive.addEntry(
            with: "\(packageDirectoryName)/Manifest.json",
            type: .file,
            uncompressedSize: Int64(manifest.count),
            provider: { position, size in
                manifest[Int(position)..<Int(position) + size]
            }
        )
        try archive.addEntry(
            with: "\(packageDirectoryName)/Data/weights.bin",
            type: .file,
            uncompressedSize: Int64(weights.count),
            provider: { position, size in
                weights[Int(position)..<Int(position) + size]
            }
        )
        return archive.data ?? Data()
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private struct StaticDataHTTPClient: HTTPClient {
    let payload: Data
    let statusCode: Int

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // swift-format-ignore: NeverForceUnwrap
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com")!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!
        return (payload, response)
    }
}

private final class ControlledDownloadHTTPClient: HTTPClient, @unchecked Sendable {
    private struct State {
        var started = false
        var cancelled = false
        var progressHandler: (@Sendable (Int64, Int64) -> Void)?
        var continuation: CheckedContinuation<(URL, HTTPURLResponse), any Error>?
    }

    private let payload: Data
    private let state = Mutex(State())

    init(payload: Data) {
        self.payload = payload
    }

    var hasStarted: Bool { state.withLock { $0.started } }
    var wasCancelled: Bool { state.withLock { $0.cancelled } }

    func emitProgress(received: Int64, expected: Int64) {
        let handler = state.withLock { $0.progressHandler }
        handler?(received, expected)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // swift-format-ignore: NeverForceUnwrap
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.com")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        return (payload, response)
    }

    func download(
        for request: URLRequest,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> (URL, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldCancelImmediately: Bool = state.withLock { current in
                    current.started = true
                    current.progressHandler = onProgress
                    if Task.isCancelled || current.cancelled {
                        current.cancelled = true
                        return true
                    }
                    current.continuation = continuation
                    return false
                }
                if shouldCancelImmediately {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let pending = state.withLock { current -> CheckedContinuation<(URL, HTTPURLResponse), any Error>? in
                current.cancelled = true
                let cont = current.continuation
                current.continuation = nil
                return cont
            }
            pending?.resume(throwing: CancellationError())
        }
    }
}
