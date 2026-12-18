import Foundation
import Synchronization
import ZIPFoundation

/// 按需下载、SHA-256 校验、ZIP 安全解包并原子安装本地 Core ML 超分模型的管理器。
public actor LocalUpscalerModelStore: LocalUpscalerModelManaging {
    private struct DownloadProgressState: Sendable {
        var lastReportedPercent = -1
        var receivedAnyBytes = false
    }

    private let specs: [LocalUpscalerModelID: LocalUpscalerModelSpec]
    private let http: any HTTPClient
    private let rootDirectoryURL: URL
    private let onModelRemovedOrReplaced: (@Sendable (LocalUpscalerModelID) async -> Void)?

    private var statuses: [LocalUpscalerModelID: LocalUpscalerModelStatus] = [:]
    private var activeTasks: [LocalUpscalerModelID: Task<Void, Never>] = [:]
    private var activeInstallIDs: [LocalUpscalerModelID: UUID] = [:]
    private var activeWaiters:
        [LocalUpscalerModelID: [UUID: CheckedContinuation<LocalUpscalerModelStatus, any Error>]] =
            [:]
    private let progressObservers = Mutex<[LocalUpscalerModelID: [UUID: @Sendable (LocalUpscalerModelStatus) -> Void]]>(
        [:]
    )
    private var didEnsureRootDirectory = false

    public init(
        specs: [LocalUpscalerModelSpec] = LocalUpscalerModelCatalog.allSpecs,
        http: any HTTPClient,
        rootDirectoryURL: URL = URL.applicationSupportDirectory.appending(
            path: "NovelNative/UpscaleModels",
            directoryHint: .isDirectory
        ),
        onModelRemovedOrReplaced: (@Sendable (LocalUpscalerModelID) async -> Void)? = nil
    ) {
        self.specs = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, $0) })
        self.http = http
        self.rootDirectoryURL = rootDirectoryURL
        self.onModelRemovedOrReplaced = onModelRemovedOrReplaced
    }

    public nonisolated func spec(for id: LocalUpscalerModelID) -> LocalUpscalerModelSpec {
        // swift-format-ignore: NeverForceUnwrap
        specs[id] ?? LocalUpscalerModelCatalog.spec(for: id)
    }

    private var packagesDirectoryURL: URL {
        rootDirectoryURL.appending(path: "packages", directoryHint: .isDirectory)
    }

    private var tempDirectoryURL: URL {
        rootDirectoryURL.appending(path: "tmp", directoryHint: .isDirectory)
    }

    private func installedPackageDestinationURL(for id: LocalUpscalerModelID) -> URL {
        packagesDirectoryURL.appending(path: spec(for: id).packageDirectoryName, directoryHint: .isDirectory)
    }

    public func status(for id: LocalUpscalerModelID) async -> LocalUpscalerModelStatus {
        if let existing = statuses[id], existing.isBusy {
            return existing
        }
        let resolved = probeDiskStatus(for: id)
        statuses[id] = resolved
        return resolved
    }

    public func allStatuses() async -> [LocalUpscalerModelID: LocalUpscalerModelStatus] {
        var result: [LocalUpscalerModelID: LocalUpscalerModelStatus] = [:]
        for id in LocalUpscalerModelID.allCases {
            result[id] = await status(for: id)
        }
        return result
    }

    public func installedPackageURL(for id: LocalUpscalerModelID) async -> URL? {
        let current = await status(for: id)
        guard current.isInstalled else { return nil }
        return installedPackageDestinationURL(for: id)
    }

    @discardableResult
    public func install(
        _ id: LocalUpscalerModelID,
        onProgress: (@Sendable (LocalUpscalerModelStatus) -> Void)? = nil
    ) async throws(LocalUpscalerModelError) -> LocalUpscalerModelStatus {
        let current = await status(for: id)
        if current.isInstalled {
            onProgress?(current)
            return current
        }

        let observerID = UUID()
        if let onProgress {
            progressObservers.withLock { $0[id, default: [:]][observerID] = onProgress }
        }
        defer {
            progressObservers.withLock {
                $0[id]?.removeValue(forKey: observerID)
                if $0[id]?.isEmpty == true {
                    $0.removeValue(forKey: id)
                }
            }
        }

        let installID: UUID
        if let existingInstallID = activeInstallIDs[id], activeTasks[id] != nil {
            installID = existingInstallID
            if let busyStatus = statuses[id], busyStatus.isBusy {
                onProgress?(busyStatus)
            }
        } else {
            let newInstallID = UUID()
            activeInstallIDs[id] = newInstallID
            activeWaiters[id] = [:]
            let newTask = Task<Void, Never> {
                let outcome: Result<LocalUpscalerModelStatus, any Error>
                do {
                    let result = try await self.performInstall(id: id, installID: newInstallID)
                    outcome = .success(result)
                } catch {
                    outcome = .failure(error)
                }
                self.finishInstallTask(id: id, installID: newInstallID, outcome: outcome)
            }
            activeTasks[id] = newTask
            installID = newInstallID
        }

        let waiterID = UUID()
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if Task.isCancelled || activeInstallIDs[id] != installID {
                        continuation.resume(throwing: CancellationError())
                        if activeInstallIDs[id] == installID, activeWaiters[id]?.isEmpty ?? true {
                            Task {
                                await self.handleWaiterCancelled(id: id, installID: installID, waiterID: waiterID)
                            }
                        }
                        return
                    }
                    activeWaiters[id, default: [:]][waiterID] = continuation
                }
            } onCancel: {
                Task {
                    await self.handleWaiterCancelled(id: id, installID: installID, waiterID: waiterID)
                }
            }
        } catch let modelError as LocalUpscalerModelError {
            throw modelError
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .ioFailed
        }
    }

    public func cancelDownload(for id: LocalUpscalerModelID) async {
        activeInstallIDs.removeValue(forKey: id)
        let pendingWaiters = activeWaiters.removeValue(forKey: id) ?? [:]
        if let task = activeTasks.removeValue(forKey: id) {
            task.cancel()
        }
        cleanupTempArtifacts(for: id)
        let refreshed = probeDiskStatus(for: id)
        statuses[id] = refreshed
        broadcast(refreshed, for: id)
        for continuation in pendingWaiters.values {
            continuation.resume(throwing: LocalUpscalerModelError.cancelled)
        }
    }

    private func finishInstallTask(
        id: LocalUpscalerModelID,
        installID: UUID,
        outcome: Result<LocalUpscalerModelStatus, any Error>
    ) {
        guard activeInstallIDs[id] == installID else { return }
        activeTasks.removeValue(forKey: id)
        activeInstallIDs.removeValue(forKey: id)
        let waiters = activeWaiters.removeValue(forKey: id) ?? [:]
        for continuation in waiters.values {
            continuation.resume(with: outcome)
        }
    }

    private func handleWaiterCancelled(id: LocalUpscalerModelID, installID: UUID, waiterID: UUID) async {
        if let continuation = activeWaiters[id]?.removeValue(forKey: waiterID) {
            continuation.resume(throwing: CancellationError())
        }
        guard activeInstallIDs[id] == installID, activeWaiters[id]?.isEmpty ?? true else {
            return
        }
        await cancelDownload(for: id)
    }

    private nonisolated func broadcast(_ newStatus: LocalUpscalerModelStatus, for id: LocalUpscalerModelID) {
        let callbacks = progressObservers.withLock { map -> [@Sendable (LocalUpscalerModelStatus) -> Void] in
            guard let observers = map[id] else { return [] }
            return Array(observers.values)
        }
        for callback in callbacks {
            callback(newStatus)
        }
    }

    public func remove(_ id: LocalUpscalerModelID) async throws {
        await cancelDownload(for: id)
        await onModelRemovedOrReplaced?(id)
        let targetURL = installedPackageDestinationURL(for: id)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            try FileManager.default.removeItem(at: targetURL)
        }
        statuses[id] = .notInstalled
    }

    public func removeAll() async throws {
        for id in LocalUpscalerModelID.allCases {
            try await remove(id)
        }
        if FileManager.default.fileExists(atPath: tempDirectoryURL.path) {
            try? FileManager.default.removeItem(at: tempDirectoryURL)
        }
    }

    public func totalInstalledBytes() async -> Int64 {
        var total: Int64 = 0
        for id in LocalUpscalerModelID.allCases {
            if case .installed(let bytes) = await status(for: id) {
                total += bytes
            }
        }
        return total
    }

    // MARK: - Private Pipeline

    private func performInstall(
        id: LocalUpscalerModelID,
        installID: UUID
    ) async throws(LocalUpscalerModelError) -> LocalUpscalerModelStatus {
        let modelSpec = spec(for: id)
        try ensureNotCancelled(id: id, installID: installID)
        guard modelSpec.downloadURL.scheme?.lowercased() == "https",
            DataPackFileHasher.isSafeSinglePathSegment(modelSpec.packageDirectoryName),
            DataPackFileHasher.isValidSHA256Hex(modelSpec.sha256)
        else {
            try fail(id: id, with: .checksumMismatch, installID: installID)
        }

        try ensureDirectoriesExcludedFromBackup()
        cleanupTempArtifacts(for: id)

        let initial = LocalUpscalerModelStatus.downloading(
            progress: 0,
            receivedBytes: 0,
            totalBytes: modelSpec.archiveSizeBytes
        )
        statuses[id] = initial
        broadcast(initial, for: id)

        var request = URLRequest(url: modelSpec.downloadURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 300
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("NovelNative-iOS", forHTTPHeaderField: "User-Agent")

        let fallbackTotal = modelSpec.archiveSizeBytes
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
                let progressStatus = LocalUpscalerModelStatus.downloading(
                    progress: ratio,
                    receivedBytes: received,
                    totalBytes: expectedTotal
                )
                if let self {
                    self.broadcast(progressStatus, for: id)
                    Task {
                        await self.updateDownloadingStatus(progressStatus, id: id, installID: installID)
                    }
                }
            }
        } catch {
            if activeInstallIDs[id] == installID {
                cleanupTempArtifacts(for: id)
            }
            if Task.isCancelled || activeInstallIDs[id] != installID || error is CancellationError
                || (error as? URLError)?.code == .cancelled
            {
                if activeInstallIDs[id] == installID {
                    statuses[id] = .notInstalled
                    broadcast(.notInstalled, for: id)
                }
                throw .cancelled
            }
            if progressState.withLock(\.receivedAnyBytes) {
                try fail(id: id, with: .downloadInterrupted, installID: installID)
            }
            Log.network.error("下载超分模型失败: \(String(describing: type(of: error)), privacy: .public)")
            try fail(id: id, with: .networkFailed, installID: installID)
        }

        let fileManager = FileManager.default
        defer { try? fileManager.removeItem(at: downloadedURL) }

        try ensureNotCancelled(id: id, installID: installID)
        guard (200..<300).contains(response.statusCode) else {
            try fail(
                id: id,
                with: .httpFailed(response.statusCode),
                installID: installID
            )
        }

        let zipTempURL = tempZipURL(for: id)
        let extractTempDir = tempExtractDirectoryURL(for: id)
        defer {
            try? fileManager.removeItem(at: zipTempURL)
            try? fileManager.removeItem(at: extractTempDir)
        }

        do {
            if fileManager.fileExists(atPath: zipTempURL.path) {
                try fileManager.removeItem(at: zipTempURL)
            }
            try fileManager.moveItem(at: downloadedURL, to: zipTempURL)
        } catch {
            try fail(id: id, with: .ioFailed, installID: installID)
        }

        try ensureNotCancelled(id: id, installID: installID)
        statuses[id] = .verifying
        broadcast(.verifying, for: id)

        let hashed: (sha256Hex: String, size: Int64)
        do {
            hashed = try DataPackFileHasher.sha256HexAndSize(of: zipTempURL)
        } catch .cancelled {
            if activeInstallIDs[id] == installID {
                statuses[id] = .notInstalled
                broadcast(.notInstalled, for: id)
            }
            throw .cancelled
        } catch {
            try fail(id: id, with: .ioFailed, installID: installID)
        }

        try ensureNotCancelled(id: id, installID: installID)
        let maxArchiveBytes = max(modelSpec.archiveSizeBytes * 2, 256 * 1024 * 1024)
        guard hashed.size <= maxArchiveBytes,
            hashed.sha256Hex == modelSpec.sha256.lowercased()
        else {
            try fail(id: id, with: .checksumMismatch, installID: installID)
        }

        let extractedPackageURL: URL
        do {
            extractedPackageURL = try safelyExtractMLPackage(
                fromZipAt: zipTempURL,
                toStagingDirectory: extractTempDir,
                expectedPackageName: modelSpec.packageDirectoryName
            )
        } catch let extractError {
            try fail(id: id, with: extractError, installID: installID)
        }

        try ensureNotCancelled(id: id, installID: installID)
        await onModelRemovedOrReplaced?(id)
        try ensureNotCancelled(id: id, installID: installID)

        let destinationURL = installedPackageDestinationURL(for: id)
        do {
            if fileManager.fileExists(atPath: destinationURL.path) {
                try fileManager.removeItem(at: destinationURL)
            }
            try fileManager.moveItem(at: extractedPackageURL, to: destinationURL)
        } catch {
            try fail(id: id, with: .ioFailed, installID: installID)
        }

        let installedBytes = Self.directoryAllocatedBytes(at: destinationURL)
        let installedStatus = LocalUpscalerModelStatus.installed(bytes: installedBytes)
        statuses[id] = installedStatus
        broadcast(installedStatus, for: id)
        return installedStatus
    }

    private func safelyExtractMLPackage(
        fromZipAt zipURL: URL,
        toStagingDirectory stagingDir: URL,
        expectedPackageName: String
    ) throws(LocalUpscalerModelError) -> URL {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: stagingDir.path) {
            try? fileManager.removeItem(at: stagingDir)
        }
        do {
            try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            throw .ioFailed
        }

        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read)
        } catch {
            throw .invalidArchive
        }

        let canonicalStagingPath = stagingDir.standardizedFileURL.path
        let maxTotalUncompressedBytes: Int64 = 512 * 1024 * 1024
        var totalWritten: Int64 = 0
        var entryCount = 0

        for entry in archive {
            entryCount += 1
            if entryCount > 2_000 {
                throw .invalidArchive
            }
            if entry.type == .symlink {
                throw .invalidArchive
            }
            let relativePath = entry.path
            guard !relativePath.isEmpty,
                !relativePath.hasPrefix("/"),
                !relativePath.split(separator: "/").contains("..")
            else {
                throw .invalidArchive
            }
            let destination = stagingDir.appending(path: relativePath).standardizedFileURL
            guard destination.path.hasPrefix(canonicalStagingPath + "/") else {
                throw .invalidArchive
            }

            if entry.type == .directory {
                do {
                    try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
                } catch {
                    throw .ioFailed
                }
                continue
            }

            totalWritten += Int64(entry.uncompressedSize)
            guard totalWritten <= maxTotalUncompressedBytes else {
                throw .invalidArchive
            }

            let parentDir = destination.deletingLastPathComponent()
            do {
                try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
                _ = try archive.extract(entry, to: destination)
            } catch {
                throw .invalidArchive
            }
        }

        let candidatePackage = stagingDir.appending(path: expectedPackageName, directoryHint: .isDirectory)
        guard Self.isValidMLPackageDirectory(at: candidatePackage) else {
            throw .invalidArchive
        }
        return candidatePackage
    }

    private func probeDiskStatus(for id: LocalUpscalerModelID) -> LocalUpscalerModelStatus {
        let url = installedPackageDestinationURL(for: id)
        guard Self.isValidMLPackageDirectory(at: url) else {
            return .notInstalled
        }
        return .installed(bytes: Self.directoryAllocatedBytes(at: url))
    }

    private static func isValidMLPackageDirectory(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else {
            return false
        }
        let manifestURL = url.appending(path: "Manifest.json", directoryHint: .notDirectory)
        return FileManager.default.fileExists(atPath: manifestURL.path)
    }

    private static func directoryAllocatedBytes(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: Array(keys)
            )
        else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: keys),
                values.isRegularFile == true,
                let size = values.fileSize
            {
                total += Int64(size)
            }
        }
        return total
    }

    private func updateDownloadingStatus(
        _ newStatus: LocalUpscalerModelStatus,
        id: LocalUpscalerModelID,
        installID: UUID
    ) {
        guard activeInstallIDs[id] == installID else { return }
        guard case .downloading(let newProgress, _, _) = newStatus,
            case .downloading(let oldProgress, _, _) = statuses[id],
            newProgress >= oldProgress
        else {
            return
        }
        statuses[id] = newStatus
    }

    private func ensureNotCancelled(
        id: LocalUpscalerModelID,
        installID: UUID
    ) throws(LocalUpscalerModelError) {
        if Task.isCancelled || activeInstallIDs[id] != installID {
            if activeInstallIDs[id] == installID {
                statuses[id] = .notInstalled
                broadcast(.notInstalled, for: id)
            }
            throw .cancelled
        }
    }

    private func fail(
        id: LocalUpscalerModelID,
        with error: LocalUpscalerModelError,
        installID: UUID
    ) throws(LocalUpscalerModelError) -> Never {
        if activeInstallIDs[id] == installID {
            let failedStatus = LocalUpscalerModelStatus.failed(error)
            statuses[id] = failedStatus
            broadcast(failedStatus, for: id)
        }
        throw error
    }

    private func tempZipURL(for id: LocalUpscalerModelID) -> URL {
        tempDirectoryURL.appending(path: "\(id.rawValue).download.zip", directoryHint: .notDirectory)
    }

    private func tempExtractDirectoryURL(for id: LocalUpscalerModelID) -> URL {
        tempDirectoryURL.appending(path: "\(id.rawValue).extract", directoryHint: .isDirectory)
    }

    private func cleanupTempArtifacts(for id: LocalUpscalerModelID) {
        let fm = FileManager.default
        try? fm.removeItem(at: tempZipURL(for: id))
        try? fm.removeItem(at: tempExtractDirectoryURL(for: id))
    }

    private func ensureDirectoriesExcludedFromBackup() throws(LocalUpscalerModelError) {
        if didEnsureRootDirectory {
            return
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: packagesDirectoryURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableRoot = rootDirectoryURL
            try mutableRoot.setResourceValues(values)
            didEnsureRootDirectory = true
        } catch {
            throw .ioFailed
        }
    }
}
