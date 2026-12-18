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
    private var activeDownloadTask: Task<Void, Never>?
    private var activeInstallID: UUID?
    private var activeWaiters: [UUID: CheckedContinuation<CooccurrenceDataPackStatus, any Error>] = [:]
    private let progressObservers = Mutex<[UUID: @Sendable (CooccurrenceDataPackStatus) -> Void]>([:])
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
            onProgress?(status)
            return status
        }

        let observerID = UUID()
        if let onProgress {
            progressObservers.withLock { $0[observerID] = onProgress }
        }
        defer {
            progressObservers.withLock { _ = $0.removeValue(forKey: observerID) }
        }

        let installID: UUID
        if let existingInstallID = activeInstallID, activeDownloadTask != nil {
            installID = existingInstallID
            if status.isBusy {
                onProgress?(status)
            }
        } else {
            failedMountSignature = nil
            let newInstallID = UUID()
            activeInstallID = newInstallID
            activeWaiters = [:]
            let newTask = Task<Void, Never> {
                let outcome: Result<CooccurrenceDataPackStatus, any Error>
                do {
                    let result = try await self.performInstall(installID: newInstallID)
                    outcome = .success(result)
                } catch {
                    outcome = .failure(error)
                }
                self.finishInstallTask(installID: newInstallID, outcome: outcome)
            }
            activeDownloadTask = newTask
            installID = newInstallID
        }

        let waiterID = UUID()
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if Task.isCancelled || activeInstallID != installID {
                        continuation.resume(throwing: CancellationError())
                        if activeInstallID == installID, activeWaiters.isEmpty {
                            Task {
                                await self.handleWaiterCancelled(installID: installID, waiterID: waiterID)
                            }
                        }
                        return
                    }
                    activeWaiters[waiterID] = continuation
                }
            } onCancel: {
                Task {
                    await self.handleWaiterCancelled(installID: installID, waiterID: waiterID)
                }
            }
        } catch let packError as CooccurrenceDataPackError {
            throw packError
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .ioFailed
        }
    }

    public func cancelDownload() async {
        activeInstallID = nil
        let pendingWaiters = activeWaiters
        activeWaiters.removeAll()
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        cleanupTempFiles()
        if mountedRepository == nil {
            status = .notInstalled
            broadcast(.notInstalled)
        }
        for continuation in pendingWaiters.values {
            continuation.resume(throwing: CooccurrenceDataPackError.cancelled)
        }
    }

    public func uninstall() async throws {
        await cancelDownload()
        mountedRepository = nil
        failedMountSignature = nil
        cleanupTempFiles()

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: installedDatabaseURL.path) {
            try fileManager.removeItem(at: installedDatabaseURL)
        }
        status = .notInstalled
    }

    private func finishInstallTask(
        installID: UUID,
        outcome: Result<CooccurrenceDataPackStatus, any Error>
    ) {
        guard activeInstallID == installID else { return }
        activeDownloadTask = nil
        activeInstallID = nil
        let waiters = activeWaiters
        activeWaiters.removeAll()
        for continuation in waiters.values {
            continuation.resume(with: outcome)
        }
    }

    private func handleWaiterCancelled(installID: UUID, waiterID: UUID) async {
        if let continuation = activeWaiters.removeValue(forKey: waiterID) {
            continuation.resume(throwing: CancellationError())
        }
        guard activeInstallID == installID, activeWaiters.isEmpty else {
            return
        }
        await cancelDownload()
    }

    private nonisolated func broadcast(_ newStatus: CooccurrenceDataPackStatus) {
        let callbacks = progressObservers.withLock { Array($0.values) }
        for callback in callbacks {
            callback(newStatus)
        }
    }

    private func updateDownloadingStatus(_ progressStatus: CooccurrenceDataPackStatus, installID: UUID) {
        guard activeInstallID == installID else { return }
        if case .downloading = status {
            status = progressStatus
        }
    }

    private func ensureNotCancelled(
        installID: UUID
    ) throws(CooccurrenceDataPackError) {
        guard !Task.isCancelled, activeInstallID == installID else {
            if activeInstallID == installID {
                cleanupTempFiles()
                if mountedRepository == nil {
                    status = .notInstalled
                }
                broadcast(.notInstalled)
            }
            throw .cancelled
        }
    }

    private func performInstall(
        installID: UUID
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus {
        try ensureNotCancelled(installID: installID)
        guard manifest.archiveURL.scheme?.lowercased() == "https",
            DataPackFileHasher.isSafeSinglePathSegment(manifest.databaseFileName),
            DataPackFileHasher.isValidSHA256Hex(manifest.archiveSHA256),
            DataPackFileHasher.isValidSHA256Hex(manifest.databaseSHA256)
        else {
            try fail(with: .checksumMismatch, installID: installID)
        }
        try ensureDirectoryExcludedFromBackup()
        cleanupTempFiles()

        let initial = CooccurrenceDataPackStatus.downloading(
            progress: 0,
            receivedBytes: 0,
            totalBytes: manifest.archiveSize
        )
        status = initial
        broadcast(initial)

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
                if let self {
                    self.broadcast(progressStatus)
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
                    broadcast(.notInstalled)
                }
                throw .cancelled
            }
            if progressState.withLock(\.receivedAnyBytes) {
                try fail(with: .downloadInterrupted, installID: installID)
            }
            Log.network.error("下载共现预测包失败: \(String(describing: type(of: error)), privacy: .public)")
            try fail(with: .networkFailed, installID: installID)
        }

        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: downloadedURL) }

        try ensureNotCancelled(installID: installID)

        guard (200..<300).contains(response.statusCode) else {
            try fail(with: .httpFailed(response.statusCode), installID: installID)
        }

        do {
            if fileManager.fileExists(atPath: downloadTempURL.path) {
                try fileManager.removeItem(at: downloadTempURL)
            }
            try fileManager.moveItem(at: downloadedURL, to: downloadTempURL)
        } catch {
            cleanupTempFiles()
            try fail(with: .ioFailed, installID: installID)
        }

        try ensureNotCancelled(installID: installID)
        status = .verifying
        broadcast(.verifying)

        let hashed: (sha256Hex: String, size: Int64)
        do {
            hashed = try DataPackFileHasher.sha256HexAndSize(of: downloadTempURL)
        } catch .cancelled {
            if activeInstallID == installID {
                cleanupTempFiles()
                status = .notInstalled
                broadcast(.notInstalled)
            }
            throw .cancelled
        } catch {
            cleanupTempFiles()
            try fail(with: error, installID: installID)
        }
        let maxArchiveBytes = max(manifest.archiveSize * 2, 256 * 1024 * 1024)
        guard hashed.size <= maxArchiveBytes,
            hashed.sha256Hex == manifest.archiveSHA256.lowercased()
        else {
            cleanupTempFiles()
            try fail(with: .checksumMismatch, installID: installID)
        }

        try ensureNotCancelled(installID: installID)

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
            try fail(with: error, installID: installID)
        }

        try ensureNotCancelled(installID: installID)

        guard decompressed.sha256Hex == manifest.databaseSHA256.lowercased() else {
            cleanupTempFiles()
            try fail(with: .checksumMismatch, installID: installID)
        }

        do {
            try verifySQLiteDatabase(at: extractTempURL, fullIntegrityCheck: true)
        } catch {
            cleanupTempFiles()
            try fail(with: .corruptedDatabase, installID: installID)
        }

        try ensureNotCancelled(installID: installID)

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
            broadcast(installedStatus)
            return installedStatus
        } catch {
            cleanupTempFiles()
            try fail(with: .installationFailed, installID: installID)
        }
    }

    private func fail(
        with error: CooccurrenceDataPackError,
        installID: UUID
    ) throws(CooccurrenceDataPackError) -> Never {
        if activeInstallID == installID {
            let failed = CooccurrenceDataPackStatus.failed(error)
            status = failed
            broadcast(failed)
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
