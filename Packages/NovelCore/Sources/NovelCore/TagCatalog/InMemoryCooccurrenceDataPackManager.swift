import Foundation
import Synchronization

/// 用于 SwiftUI 预览与单元测试的内存按需共现数据包管理器。
public final class InMemoryCooccurrenceDataPackManager: CooccurrenceDataPackManaging, Sendable {
    public let archiveSizeBytes: Int64

    private struct State {
        var status: CooccurrenceDataPackStatus
        var repository: (any CooccurrenceQuerying)?
    }

    private let state: Mutex<State>
    private let sampleRepository: any CooccurrenceQuerying
    private let installedBytes: Int64
    private let version: String
    private let simulatedFailure: CooccurrenceDataPackError?

    public init(
        initiallyInstalled: Bool = false,
        repository: any CooccurrenceQuerying = InMemoryCooccurrenceRepository.previewSample(),
        archiveSizeBytes: Int64 = CooccurrenceDataPackManifest.defaultManifest.archiveSize,
        installedBytes: Int64 = CooccurrenceDataPackManifest.defaultManifest.databaseSize,
        version: String = CooccurrenceDataPackManifest.defaultManifest.dataVersion,
        simulatedFailure: CooccurrenceDataPackError? = nil
    ) {
        self.archiveSizeBytes = archiveSizeBytes
        self.sampleRepository = repository
        self.installedBytes = installedBytes
        self.version = version
        self.simulatedFailure = simulatedFailure
        let initialStatus: CooccurrenceDataPackStatus =
            initiallyInstalled ? .installed(bytes: installedBytes, version: version) : .notInstalled
        self.state = Mutex(
            State(
                status: initialStatus,
                repository: initiallyInstalled ? repository : nil
            )
        )
    }

    public func currentStatus() async -> CooccurrenceDataPackStatus {
        state.withLock { $0.status }
    }

    public func activeRepository() async -> (any CooccurrenceQuerying)? {
        state.withLock { $0.repository }
    }

    @discardableResult
    public func install(
        onProgress: (@Sendable (CooccurrenceDataPackStatus) -> Void)? = nil
    ) async throws(CooccurrenceDataPackError) -> CooccurrenceDataPackStatus {
        let half = CooccurrenceDataPackStatus.downloading(
            progress: 0.5,
            receivedBytes: archiveSizeBytes / 2,
            totalBytes: archiveSizeBytes
        )
        state.withLock { $0.status = half }
        onProgress?(half)

        if let simulatedFailure {
            let failed = CooccurrenceDataPackStatus.failed(simulatedFailure)
            state.withLock { $0.status = failed }
            onProgress?(failed)
            throw simulatedFailure
        }

        let installed = CooccurrenceDataPackStatus.installed(bytes: installedBytes, version: version)
        state.withLock {
            $0.status = installed
            $0.repository = sampleRepository
        }
        onProgress?(installed)
        return installed
    }

    public func cancelDownload() async {
        state.withLock {
            if $0.repository == nil {
                $0.status = .notInstalled
            }
        }
    }

    public func uninstall() async throws {
        state.withLock {
            $0.status = .notInstalled
            $0.repository = nil
        }
    }
}
