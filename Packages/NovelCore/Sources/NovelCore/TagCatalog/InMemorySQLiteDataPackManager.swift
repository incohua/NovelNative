import Foundation
import Synchronization

/// 用于 SwiftUI 预览与单元测试的内存 SQLite 词库包管理器。
public final class InMemorySQLiteDataPackManager: SQLiteDataPackManaging, Sendable {
    public let archiveSizeBytes: Int64
    private let state: Mutex<State>

    private struct State: Sendable {
        var status: CooccurrenceDataPackStatus
        var databaseURL: URL?
        var simulatedError: CooccurrenceDataPackError?
    }

    public init(
        archiveSizeBytes: Int64 = SQLiteDataPackManifest.fullTagCatalog.fileSize,
        initiallyInstalled: Bool = false,
        databaseURL: URL? = nil,
        simulatedError: CooccurrenceDataPackError? = nil
    ) {
        self.archiveSizeBytes = archiveSizeBytes
        let initialStatus: CooccurrenceDataPackStatus =
            initiallyInstalled
            ? .installed(bytes: archiveSizeBytes, version: "preview")
            : .notInstalled
        self.state = Mutex(
            State(
                status: initialStatus,
                databaseURL: initiallyInstalled ? databaseURL : nil,
                simulatedError: simulatedError
            )
        )
    }

    public func currentStatus() async -> CooccurrenceDataPackStatus {
        state.withLock(\.status)
    }

    public func activeDatabaseURL() async -> URL? {
        state.withLock(\.databaseURL)
    }

    @discardableResult
    public func install(
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)? = nil
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus {
        let error = state.withLock(\.simulatedError)
        if let error {
            let failed = CooccurrenceDataPackStatus.failed(error)
            state.withLock { $0.status = failed }
            onProgress?(failed)
            throw error
        }

        let mid = CooccurrenceDataPackStatus.downloading(
            progress: 0.5,
            receivedBytes: archiveSizeBytes / 2,
            totalBytes: archiveSizeBytes
        )
        state.withLock { $0.status = mid }
        onProgress?(mid)

        let installed = CooccurrenceDataPackStatus.installed(bytes: archiveSizeBytes, version: "preview")
        state.withLock { $0.status = installed }
        onProgress?(installed)
        return installed
    }

    public func cancelDownload() async {
        state.withLock { current in
            if !current.status.isInstalled {
                current.status = .notInstalled
            }
        }
    }

    public func uninstall() async throws {
        state.withLock { current in
            current.status = .notInstalled
            current.databaseURL = nil
        }
    }
}
