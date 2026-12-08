import Foundation
import GRDB
import Synchronization

/// 按需下载、SHA-256 校验、流式解压并热挂载共现预测包的生产实现。
public actor CooccurrenceDataPackManager: CooccurrenceDataPackManaging {
    private struct FailedMountSignature: Equatable {
        var fileSize: Int64
        var modificationDate: Date?
    }

    private struct DownloadProgressState: Sendable {
        var lastReportedPercent = -1
        var receivedAnyBytes = false
    }

    public nonisolated let archiveSizeBytes: Int64

    private let manifest: CooccurrenceDataPackManifest
    private let http: any HTTPClient
    private let directoryURL: URL

    private var status: CooccurrenceDataPackStatus = .notInstalled
    private var mountedRepository: GRDBCooccurrenceRepository?
    private var activeDownloadTask: Task<CooccurrenceDataPackStatus, any Error>?
    private var activeInstallID: UUID?
    private var failedMountSignature: FailedMountSignature?
    internal private(set) var mountVerificationCount = 0

    public init(
        manifest: CooccurrenceDataPackManifest = .defaultManifest,
        http: any HTTPClient,
        directoryURL: URL = URL.applicationSupportDirectory.appending(
            path: "NovelNative/DataPacks",
            directoryHint: .isDirectory
        )
    ) {
        self.manifest = manifest
        self.archiveSizeBytes = manifest.archiveSize
        self.http = http
        self.directoryURL = directoryURL
    }

    private var installedDatabaseURL: URL {
        directoryURL.appending(path: manifest.databaseFileName, directoryHint: .notDirectory)
    }

    private var downloadTempURL: URL {
        directoryURL.appending(path: "\(manifest.databaseFileName).gz.download", directoryHint: .notDirectory)
    }

    private var extractTempURL: URL {
        directoryURL.appending(path: "\(manifest.databaseFileName).tmp", directoryHint: .notDirectory)
    }

    public func currentStatus() async -> CooccurrenceDataPackStatus {
        if case .notInstalled = status {
            tryMountExistingDatabaseIfPresent()
        }
        return status
    }

    public func activeRepository() async -> (any CooccurrenceQuerying)? {
        if mountedRepository == nil {
            tryMountExistingDatabaseIfPresent()
        }
        return mountedRepository
    }

    @discardableResult
    public func install(
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)? = nil
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus {
        if case .installed = await currentStatus() {
            return status
        }

        if let existingTask = activeDownloadTask {
            do {
                return try await existingTask.value
            } catch let packError as CooccurrenceDataPackError {
                throw packError
            } catch {
                throw .cancelled
            }
        }

        failedMountSignature = nil
        let installID = UUID()
        activeInstallID = installID
        let task = Task<CooccurrenceDataPackStatus, any Error> {
            try await self.performInstall(installID: installID, onProgress: onProgress)
        }
        activeDownloadTask = task
        defer {
            if activeInstallID == installID {
                activeDownloadTask = nil
                activeInstallID = nil
            }
        }

        do {
            return try await task.value
        } catch let packError as CooccurrenceDataPackError {
            throw packError
        } catch is CancellationError {
            if activeInstallID == installID {
                cleanupTempFiles()
                status = .notInstalled
                onProgress?(.notInstalled)
            }
            throw .cancelled
        } catch {
            throw .ioFailed
        }
    }

    public func cancelDownload() async {
        activeInstallID = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        cleanupTempFiles()
        if mountedRepository == nil {
            status = .notInstalled
        }
    }

    public func uninstall() async throws {
        activeInstallID = nil
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        mountedRepository = nil
        failedMountSignature = nil
        cleanupTempFiles()

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: installedDatabaseURL.path) {
            try fileManager.removeItem(at: installedDatabaseURL)
        }
        status = .notInstalled
    }

    private func updateDownloadingStatus(_ progressStatus: CooccurrenceDataPackStatus, installID: UUID) {
        guard activeInstallID == installID else { return }
        if case .downloading = status {
            status = progressStatus
        }
    }

    private func ensureNotCancelled(
        installID: UUID,
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)?
    ) throws(CooccurrenceDataPackError) {
        guard !Task.isCancelled, activeInstallID == installID else {
            if activeInstallID == installID {
                cleanupTempFiles()
                if mountedRepository == nil {
                    status = .notInstalled
                }
                onProgress?(.notInstalled)
            }
            throw .cancelled
        }
    }

    private func performInstall(
        installID: UUID,
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)?
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus {
        try ensureNotCancelled(installID: installID, onProgress: onProgress)
        guard manifest.archiveURL.scheme?.lowercased() == "https",
            DataPackFileHasher.isSafeSinglePathSegment(manifest.databaseFileName),
            DataPackFileHasher.isValidSHA256Hex(manifest.archiveSHA256),
            DataPackFileHasher.isValidSHA256Hex(manifest.databaseSHA256)
        else {
            try fail(with: .checksumMismatch, installID: installID, onProgress: onProgress)
        }
        try ensureDirectoryExcludedFromBackup()
        cleanupTempFiles()

        let initial = CooccurrenceDataPackStatus.downloading(
            progress: 0,
            receivedBytes: 0,
            totalBytes: manifest.archiveSize
        )
        status = initial
        onProgress?(initial)

        var request = URLRequest(url: manifest.archiveURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 300

        let fallbackTotal = manifest.archiveSize
        let progressState = Mutex(DownloadProgressState())
        let downloadedURL: URL
        let response: HTTPURLResponse
        do {
            (downloadedURL, response) = try await http.download(for: request) { [weak self] received, expected in
                let expectedTotal = expected > 0 ? expected : fallbackTotal
                let ratio = expectedTotal > 0 ? min(Double(received) / Double(expectedTotal), 1.0) : 0
                let percent = Int((ratio * 100).rounded(.down))
                let shouldEmit: Bool = progressState.withLock { current in
                    if received > 0 {
                        current.receivedAnyBytes = true
                    }
                    guard percent != current.lastReportedPercent else {
                        return false
                    }
                    current.lastReportedPercent = percent
                    return true
                }
                guard shouldEmit else { return }
                let progressStatus = CooccurrenceDataPackStatus.downloading(
                    progress: ratio,
                    receivedBytes: received,
                    totalBytes: expectedTotal
                )
                onProgress?(progressStatus)
                if let self {
                    Task {
                        await self.updateDownloadingStatus(progressStatus, installID: installID)
                    }
                }
            }
        } catch {
            if activeInstallID == installID {
                cleanupTempFiles()
            }
            if Task.isCancelled || activeInstallID != installID || error is CancellationError
                || (error as? URLError)?.code == .cancelled
            {
                if activeInstallID == installID {
                    status = .notInstalled
                    onProgress?(.notInstalled)
                }
                throw .cancelled
            }
            if progressState.withLock(\.receivedAnyBytes) {
                try fail(with: .downloadInterrupted, installID: installID, onProgress: onProgress)
            }
            Log.network.error("下载共现预测包失败: \(String(describing: type(of: error)), privacy: .public)")
            try fail(with: .networkFailed, installID: installID, onProgress: onProgress)
        }

        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: downloadedURL) }

        try ensureNotCancelled(installID: installID, onProgress: onProgress)

        guard (200..<300).contains(response.statusCode) else {
            try fail(with: .httpFailed(response.statusCode), installID: installID, onProgress: onProgress)
        }

        do {
            if fileManager.fileExists(atPath: downloadTempURL.path) {
                try fileManager.removeItem(at: downloadTempURL)
            }
            try fileManager.moveItem(at: downloadedURL, to: downloadTempURL)
        } catch {
            cleanupTempFiles()
            try fail(with: .ioFailed, installID: installID, onProgress: onProgress)
        }

        try ensureNotCancelled(installID: installID, onProgress: onProgress)
        status = .verifying
        onProgress?(.verifying)

        let hashed: (sha256Hex: String, size: Int64)
        do {
            hashed = try DataPackFileHasher.sha256HexAndSize(of: downloadTempURL)
        } catch .cancelled {
            if activeInstallID == installID {
                cleanupTempFiles()
                status = .notInstalled
                onProgress?(.notInstalled)
            }
            throw .cancelled
        } catch {
            cleanupTempFiles()
            try fail(with: error, installID: installID, onProgress: onProgress)
        }
        let maxArchiveBytes = max(manifest.archiveSize * 2, 256 * 1024 * 1024)
        guard hashed.size <= maxArchiveBytes,
            hashed.sha256Hex == manifest.archiveSHA256.lowercased()
        else {
            cleanupTempFiles()
            try fail(with: .checksumMismatch, installID: installID, onProgress: onProgress)
        }

        try ensureNotCancelled(installID: installID, onProgress: onProgress)

        let maxDatabaseBytes = max(manifest.databaseSize * 2, 512 * 1024 * 1024)
        let decompressed: GzipFileDecompressor.OutputSummary
        do {
            decompressed = try GzipFileDecompressor.decompress(
                sourceURL: downloadTempURL,
                destinationURL: extractTempURL,
                maxOutputBytes: maxDatabaseBytes
            )
        } catch {
            cleanupTempFiles()
            try fail(with: error, installID: installID, onProgress: onProgress)
        }

        try ensureNotCancelled(installID: installID, onProgress: onProgress)

        guard decompressed.sha256Hex == manifest.databaseSHA256.lowercased() else {
            cleanupTempFiles()
            try fail(with: .checksumMismatch, installID: installID, onProgress: onProgress)
        }

        do {
            try verifySQLiteDatabase(at: extractTempURL, fullIntegrityCheck: true)
        } catch {
            cleanupTempFiles()
            try fail(with: .corruptedDatabase, installID: installID, onProgress: onProgress)
        }

        try ensureNotCancelled(installID: installID, onProgress: onProgress)

        // 先释放旧句柄，再原子替换正式文件
        mountedRepository = nil
        do {
            if fileManager.fileExists(atPath: installedDatabaseURL.path) {
                _ = try fileManager.replaceItemAt(installedDatabaseURL, withItemAt: extractTempURL)
            } else {
                try fileManager.moveItem(at: extractTempURL, to: installedDatabaseURL)
            }
            try? fileManager.removeItem(at: downloadTempURL)
            let repo = try GRDBCooccurrenceRepository(databaseURL: installedDatabaseURL)
            mountedRepository = repo
            failedMountSignature = nil
            let installedStatus = CooccurrenceDataPackStatus.installed(
                bytes: decompressed.uncompressedBytes,
                version: manifest.dataVersion
            )
            status = installedStatus
            onProgress?(installedStatus)
            return installedStatus
        } catch {
            cleanupTempFiles()
            try fail(with: .installationFailed, installID: installID, onProgress: onProgress)
        }
    }

    private func fail(
        with error: CooccurrenceDataPackError,
        installID: UUID,
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)?
    ) throws(CooccurrenceDataPackError) -> Never {
        if activeInstallID == installID {
            let failed = CooccurrenceDataPackStatus.failed(error)
            status = failed
            onProgress?(failed)
        }
        throw error
    }

    private func tryMountExistingDatabaseIfPresent() {
        let fileManager = FileManager.default
        let path = installedDatabaseURL.path
        guard fileManager.fileExists(atPath: path) else {
            failedMountSignature = nil
            mountedRepository = nil
            status = .notInstalled
            return
        }

        let attrs = try? fileManager.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let signature = FailedMountSignature(
            fileSize: size,
            modificationDate: attrs?[.modificationDate] as? Date
        )
        if failedMountSignature == signature {
            return
        }

        mountVerificationCount += 1
        do {
            try verifySQLiteDatabase(at: installedDatabaseURL, fullIntegrityCheck: false)
            let repo = try GRDBCooccurrenceRepository(databaseURL: installedDatabaseURL)
            failedMountSignature = nil
            mountedRepository = repo
            status = .installed(bytes: size > 0 ? size : manifest.databaseSize, version: manifest.dataVersion)
        } catch {
            Log.storage.error("挂载已有共现预测库失败: \(String(describing: error))")
            failedMountSignature = signature
            mountedRepository = nil
            status = .notInstalled
        }
    }

    private func verifySQLiteDatabase(at url: URL, fullIntegrityCheck: Bool) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let actualSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard actualSize > 0 else {
            throw CooccurrenceDataPackError.corruptedDatabase
        }
        if !fullIntegrityCheck, manifest.databaseSize > 0, actualSize != manifest.databaseSize {
            throw CooccurrenceDataPackError.corruptedDatabase
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 16),
            let headerString = String(data: header, encoding: .ascii),
            headerString.hasPrefix("SQLite format 3")
        else {
            throw CooccurrenceDataPackError.corruptedDatabase
        }

        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: url.path, configuration: config)
        let isValid = try queue.read { db in
            if fullIntegrityCheck {
                let quickCheck = try String.fetchOne(db, sql: "PRAGMA quick_check(1)")
                guard quickCheck?.lowercased() == "ok" else { return false }
            }
            let hasTags = try db.tableExists("tags")
            let hasEdges = try db.tableExists("edges")
            return hasTags && hasEdges
        }
        if !isValid {
            throw CooccurrenceDataPackError.corruptedDatabase
        }
    }

    private func ensureDirectoryExcludedFromBackup() throws(CooccurrenceDataPackError) {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            var excludedURL = directoryURL
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try excludedURL.setResourceValues(resourceValues)
        } catch {
            Log.storage.error("创建共现数据包目录失败: \(String(describing: error))")
            throw .ioFailed
        }
    }

    private func cleanupTempFiles() {
        let fileManager = FileManager.default
        try? fileManager.removeItem(at: downloadTempURL)
        try? fileManager.removeItem(at: extractTempURL)
    }
}
