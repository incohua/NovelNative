import Foundation

/// 管理后台生图待恢复元数据（`<taskID>.meta.json`）的读写、过期清理与响应体补录解码。
public struct PendingGenerationRecoveryStore: Sendable {
    public static let shared = PendingGenerationRecoveryStore()

    public static let defaultDirectoryURL: URL = URL.applicationSupportDirectory.appending(
        path: "NovelNative/PendingUploads",
        directoryHint: .isDirectory
    )

    @TaskLocal
    public static var currentTaskID: String?

    public let directoryURL: URL

    public init(directoryURL: URL = defaultDirectoryURL) {
        self.directoryURL = directoryURL
    }

    /// 在当前异步任务作用域内绑定待恢复任务 ID，供底层后台传输自动关联 `taskDescription`。
    public static func withTaskID<T, E: Error>(
        _ taskID: String,
        isolation: isolated (any Actor)? = #isolation,
        operation: () async throws(E) -> T
    ) async throws(E) -> T {
        let result: Result<T, E> = await $currentTaskID.withValue(taskID) {
            do throws(E) {
                return .success(try await operation())
            } catch {
                return .failure(error)
            }
        }
        return try result.get()
    }

    /// 持久化待恢复任务元数据（使用锁屏可写的首次解锁后保护等级）。
    public func save(_ metadata: PendingGenerationMetadata) throws {
        let safeID = try validatedTaskID(metadata.taskID)
        try ensureDirectoryExists()
        let encoded = try JSONEncoder().encode(metadata)
        let targetURL = metadataFileURL(forSafeTaskID: safeID)
        try encoded.write(to: targetURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// 读取指定 `taskID` 的待恢复元数据；不存在或格式损坏时返回 `nil`。
    public func load(taskID: String) -> PendingGenerationMetadata? {
        guard let safeID = try? validatedTaskID(taskID) else {
            return nil
        }
        let targetURL = metadataFileURL(forSafeTaskID: safeID)
        guard let data = try? Data(contentsOf: targetURL) else {
            return nil
        }
        return try? JSONDecoder().decode(PendingGenerationMetadata.self, from: data)
    }

    /// 读取目录中全部有效的待恢复元数据，按创建时间倒序排列。
    public func loadAll() -> [PendingGenerationMetadata] {
        guard FileManager.default.fileExists(atPath: directoryURL.path(percentEncoded: false)),
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }

        let decoder = JSONDecoder()
        var items: [PendingGenerationMetadata] = []
        for url in urls where url.lastPathComponent.hasSuffix(".meta.json") {
            if let data = try? Data(contentsOf: url),
                let metadata = try? decoder.decode(PendingGenerationMetadata.self, from: data)
            {
                items.append(metadata)
            }
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    /// 删除指定 `taskID` 对应的元数据文件（不存在时幂等忽略）。
    public func remove(taskID: String) {
        guard let safeID = try? validatedTaskID(taskID) else {
            return
        }
        let targetURL = metadataFileURL(forSafeTaskID: safeID)
        guard FileManager.default.fileExists(atPath: targetURL.path(percentEncoded: false)) else {
            return
        }
        try? FileManager.default.removeItem(at: targetURL)
    }

    /// 清理超过有效期的元数据文件以及残留在目录中的孤立临时传输文件。
    public func pruneExpired(maxAge: TimeInterval = 3_600, now: Date = Date.now) {
        guard FileManager.default.fileExists(atPath: directoryURL.path(percentEncoded: false)),
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return
        }

        let cutoff = now.addingTimeInterval(-maxAge)
        let decoder = JSONDecoder()
        for url in urls {
            let name = url.lastPathComponent
            if name.hasSuffix(".meta.json") {
                if let data = try? Data(contentsOf: url),
                    let metadata = try? decoder.decode(PendingGenerationMetadata.self, from: data)
                {
                    if metadata.createdAt < cutoff {
                        try? FileManager.default.removeItem(at: url)
                    }
                } else {
                    try? FileManager.default.removeItem(at: url)
                }
            } else if name.hasSuffix(".req") || name.hasSuffix(".resp") {
                if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                    let modifiedAt = values.contentModificationDate,
                    modifiedAt < cutoff
                {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    /// 解码后台恢复得到的完整响应体，自动按流式 SSE、同步 ZIP/JSON/裸图或外链 URL 提取最终成图。
    public func decodeRecoveredImages(
        from responseData: Data,
        isStreaming: Bool,
        remoteImageFetcher: (@Sendable (URL) async throws(APIError) -> Data)? = nil
    ) async throws(APIError) -> [GeneratedImage] {
        guard !responseData.isEmpty else {
            throw .invalidResponse
        }

        if isStreaming {
            let parser = SSELineParser(finalOnly: true)
            var finalBySample: [Int: GeneratedImage] = [:]
            do {
                let events = try await parser.append(responseData)
                for event in events where event.isFinal {
                    finalBySample[event.sampleIndex] = GeneratedImage(
                        data: event.imageData,
                        index: event.sampleIndex,
                        format: event.format
                    )
                }
                let trailing = try await parser.finish()
                for event in trailing where event.isFinal {
                    finalBySample[event.sampleIndex] = GeneratedImage(
                        data: event.imageData,
                        index: event.sampleIndex,
                        format: event.format
                    )
                }
            } catch let error {
                if case .invalidResponse = error {
                    // 若服务端实际返回了非 SSE 负载（例如同步降级或外链 JSON），继续尝试通用解码器
                    return try await Self.decodeNonStreamingImages(
                        from: responseData,
                        remoteImageFetcher: remoteImageFetcher
                    )
                }
                throw error
            }

            let finals = finalBySample.keys.sorted().compactMap { finalBySample[$0] }
            if !finals.isEmpty {
                return finals
            }
            return try await Self.decodeNonStreamingImages(
                from: responseData,
                remoteImageFetcher: remoteImageFetcher
            )
        }

        return try await Self.decodeNonStreamingImages(
            from: responseData,
            remoteImageFetcher: remoteImageFetcher
        )
    }

    private static func decodeNonStreamingImages(
        from responseData: Data,
        remoteImageFetcher: (@Sendable (URL) async throws(APIError) -> Data)?
    ) async throws(APIError) -> [GeneratedImage] {
        do {
            return try ImagePayloadDecoder.decodeImages(from: responseData)
        } catch let decodeError {
            guard let remoteImageFetcher,
                let remoteURLs = ImagePayloadDecoder.extractRemoteImageURLs(from: responseData),
                !remoteURLs.isEmpty
            else {
                throw decodeError
            }

            var downloaded: [GeneratedImage] = []
            downloaded.reserveCapacity(remoteURLs.count)
            for (index, url) in remoteURLs.enumerated() {
                let imageBytes = try await remoteImageFetcher(url)
                guard let format = ImagePayloadDecoder.detectImageFormat(in: imageBytes) else {
                    throw .invalidResponse
                }
                downloaded.append(
                    GeneratedImage(data: imageBytes, index: index, seed: nil, format: format)
                )
            }
            return downloaded
        }
    }

    private func metadataFileURL(forSafeTaskID safeID: String) -> URL {
        directoryURL.appending(path: "\(safeID).meta.json", directoryHint: .notDirectory)
    }

    private func ensureDirectoryExists() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        #if os(iOS)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: directoryURL.path(percentEncoded: false)
            )
        #endif
        var mutableDirectory = directoryURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableDirectory.setResourceValues(values)
    }

    private func validatedTaskID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            !trimmed.contains(where: { $0 == "/" || $0 == "\\" }),
            trimmed != ".",
            trimmed != ".."
        else {
            throw CocoaError(.fileNoSuchFile)
        }
        return trimmed
    }
}
