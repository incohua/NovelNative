import Foundation
import Synchronization

/// 预览与单元测试使用的内存超分模型仓库桩，严禁在生产构造器中作为默认值注入。
public actor InMemoryLocalUpscalerModelStore: LocalUpscalerModelManaging {
    private let specs: [LocalUpscalerModelID: LocalUpscalerModelSpec]
    private var statuses: [LocalUpscalerModelID: LocalUpscalerModelStatus]
    private var installedURLs: [LocalUpscalerModelID: URL]
    private var failNextInstallWith: LocalUpscalerModelError?

    public init(
        specs: [LocalUpscalerModelSpec] = LocalUpscalerModelCatalog.allSpecs,
        installedIDs: Set<LocalUpscalerModelID> = []
    ) {
        self.specs = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, $0) })
        var initialStatuses: [LocalUpscalerModelID: LocalUpscalerModelStatus] = [:]
        var initialURLs: [LocalUpscalerModelID: URL] = [:]
        for spec in specs {
            if installedIDs.contains(spec.id) {
                initialStatuses[spec.id] = .installed(bytes: spec.archiveSizeBytes)
                initialURLs[spec.id] = URL(fileURLWithPath: "/tmp/inmemory/\(spec.packageDirectoryName)")
            } else {
                initialStatuses[spec.id] = .notInstalled
            }
        }
        self.statuses = initialStatuses
        self.installedURLs = initialURLs
    }

    public func setFailNextInstall(_ error: LocalUpscalerModelError?) {
        failNextInstallWith = error
    }

    public nonisolated func spec(for id: LocalUpscalerModelID) -> LocalUpscalerModelSpec {
        // swift-format-ignore: NeverForceUnwrap
        specs[id] ?? LocalUpscalerModelCatalog.spec(for: id)
    }

    public func status(for id: LocalUpscalerModelID) async -> LocalUpscalerModelStatus {
        statuses[id] ?? .notInstalled
    }

    public func allStatuses() async -> [LocalUpscalerModelID: LocalUpscalerModelStatus] {
        statuses
    }

    public func installedPackageURL(for id: LocalUpscalerModelID) async -> URL? {
        installedURLs[id]
    }

    @discardableResult
    public func install(
        _ id: LocalUpscalerModelID,
        onProgress: (@Sendable (LocalUpscalerModelStatus) -> Void)?
    ) async throws(LocalUpscalerModelError) -> LocalUpscalerModelStatus {
        if let existing = statuses[id], existing.isInstalled {
            return existing
        }
        if let error = failNextInstallWith {
            failNextInstallWith = nil
            let failed = LocalUpscalerModelStatus.failed(error)
            statuses[id] = failed
            onProgress?(failed)
            throw error
        }
        let targetSpec = spec(for: id)
        let downloading = LocalUpscalerModelStatus.downloading(
            progress: 0.5,
            receivedBytes: targetSpec.archiveSizeBytes / 2,
            totalBytes: targetSpec.archiveSizeBytes
        )
        statuses[id] = downloading
        onProgress?(downloading)
        let installed = LocalUpscalerModelStatus.installed(bytes: targetSpec.archiveSizeBytes)
        statuses[id] = installed
        installedURLs[id] = URL(fileURLWithPath: "/tmp/inmemory/\(targetSpec.packageDirectoryName)")
        onProgress?(installed)
        return installed
    }

    public func cancelDownload(for id: LocalUpscalerModelID) async {
        if let current = statuses[id], !current.isInstalled {
            statuses[id] = .notInstalled
        }
    }

    public func remove(_ id: LocalUpscalerModelID) async throws {
        statuses[id] = .notInstalled
        installedURLs.removeValue(forKey: id)
    }

    public func removeAll() async throws {
        for id in statuses.keys {
            statuses[id] = .notInstalled
        }
        installedURLs.removeAll()
    }

    public func totalInstalledBytes() async -> Int64 {
        statuses.values.reduce(0) { sum, status in
            if case .installed(let bytes) = status {
                return sum + bytes
            }
            return sum
        }
    }
}
