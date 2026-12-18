#if os(iOS)
    import Foundation
    import Synchronization

    /// 基于系统 `URLSessionConfiguration.background` 的 iOS 后台网络传输器。
    ///
    /// 位于无默认主线程隔离的 `NovelCore` 模块，通过 `Synchronization.Mutex` 保证并发安全。
    /// 遵循 `NSURLSession.h` 契约：后台 `uploadTask` 不会触发 `didReceiveResponse`，
    /// 因此在首次 `didReceiveData`（或空响应 `didCompleteWithError`）时提取 `HTTPURLResponse`。
    public final class BackgroundURLSessionTransport: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        public static let shared = BackgroundURLSessionTransport()
        public static let sessionIdentifier = "com.incohua.novelnative.bg-generation"
        /// 单次后台任务允许镜像落盘与恢复的最大响应体字节数（128 MiB），防止恶意流式响应打满磁盘或触发恢复 OOM 循环。
        public static let maxResponseBytes = 128 * 1024 * 1024

        private let identifier: String
        private let uploadsDirectoryURL: URL
        private let sessionBox = Mutex<URLSession?>(nil)
        private let state = Mutex(TransportState())

        public init(
            identifier: String = sessionIdentifier,
            uploadsDirectoryURL: URL = PendingGenerationRecoveryStore.defaultDirectoryURL
        ) {
            self.identifier = identifier
            self.uploadsDirectoryURL = uploadsDirectoryURL
            super.init()
        }

        /// 当 App 在后台被系统回收后由 `nsurlsessiond` 唤醒并完成孤立上传任务时触发。
        ///
        /// 回调参数依次为：关联的恢复元数据 `taskID`、完整响应体字节、以及 `HTTPURLResponse`。
        /// 异步回调完成前，传输器会延后触发系统的 `handleEventsForBackgroundURLSession` 完成闭包，确保补录落盘不被提前挂起。
        public var onRecoveredResponse: (@Sendable (String, Data, HTTPURLResponse) async -> Void)? {
            get {
                state.withLock { $0.onRecoveredResponse }
            }
            set {
                let buffered: [OrphanRecovery] = state.withLock { current in
                    current.onRecoveredResponse = newValue
                    guard newValue != nil, !current.pendingOrphanRecoveries.isEmpty else {
                        return []
                    }
                    let items = current.pendingOrphanRecoveries
                    current.pendingOrphanRecoveries.removeAll()
                    current.inFlightRecoveryCount += items.count
                    return items
                }
                if let handler = newValue {
                    for item in buffered {
                        Task { [weak self] in
                            await handler(item.taskID, item.data, item.response)
                            self?.cleanupFile(at: item.respURL)
                            self?.finishOneOrphanRecovery()
                        }
                    }
                }
            }
        }

        /// 当孤立后台任务失败或响应体为空时触发，用于及时清理已失效的恢复元数据。
        public var onOrphanFailure: (@Sendable (String) -> Void)? {
            get {
                state.withLock { $0.onOrphanFailure }
            }
            set {
                let buffered: [String] = state.withLock { current in
                    current.onOrphanFailure = newValue
                    guard newValue != nil, !current.pendingOrphanFailures.isEmpty else {
                        return []
                    }
                    let items = current.pendingOrphanFailures
                    current.pendingOrphanFailures.removeAll()
                    return items
                }
                if let handler = newValue {
                    for taskID in buffered {
                        handler(taskID)
                    }
                }
            }
        }

        /// 在普通冷启动检测到存在未过期恢复元数据时主动重连同标识符后台会话，承接已完成的孤立任务事件。
        public func reconnectIfNeeded() {
            _ = ensureSession()
        }

        /// 承接 `UIApplicationDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`。
        public func registerBackgroundEventsCompletionHandler(
            _ completionHandler: @escaping @MainActor @Sendable () -> Void,
            forIdentifier identifier: String
        ) {
            guard identifier == self.identifier else {
                Task { @MainActor in
                    completionHandler()
                }
                return
            }
            state.withLock { current in
                current.backgroundCompletionHandlers.append(completionHandler)
                current.didFinishBackgroundEvents = false
            }
            _ = ensureSession()
        }

        /// 通过后台 `uploadTask(with:fromFile:)` 发送请求并等待完整响应体。
        public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (chunkStream, response) = try await stream(for: request)
            var collected = Data()
            for try await chunk in chunkStream {
                guard collected.count + chunk.count <= Self.maxResponseBytes else {
                    throw APIError.invalidResponse
                }
                collected.append(chunk)
            }
            return (collected, response)
        }

        /// 通过后台 `uploadTask(with:fromFile:)` 发送请求并按网络分片流式返回响应体。
        public func stream(
            for request: URLRequest
        ) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse) {
            try ensureUploadsDirectoryExists()

            let uploadID = UUID().uuidString
            let metadataTaskID = PendingGenerationRecoveryStore.currentTaskID
            let taskDescription = metadataTaskID.map { "\($0)|\(uploadID)" } ?? uploadID
            let reqURL = uploadsDirectoryURL.appending(path: "\(uploadID).req", directoryHint: .notDirectory)
            let respURL = uploadsDirectoryURL.appending(path: "\(uploadID).resp", directoryHint: .notDirectory)

            try writeUploadFile(for: request, to: reqURL)
            let responseMirror = openResponseMirrorFile(at: respURL)

            var strippedRequest = request
            strippedRequest.httpBody = nil
            strippedRequest.httpBodyStream = nil

            let session = ensureSession()
            let uploadTask = session.uploadTask(with: strippedRequest, fromFile: reqURL)
            uploadTask.prefersIncrementalDelivery = true
            uploadTask.taskDescription = taskDescription

            let taskIdentifier = uploadTask.taskIdentifier
            let (chunkStream, streamContinuation) = AsyncThrowingStream.makeStream(
                of: Data.self,
                throwing: (any Error).self
            )
            streamContinuation.onTermination = { [weak self] termination in
                if case .cancelled = termination {
                    self?.cancelTask(identifier: taskIdentifier)
                }
            }

            let requestTimeout = request.timeoutInterval
            let httpResponse: HTTPURLResponse = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { headerContinuation in
                    let timeoutTask: Task<Void, Never>?
                    if requestTimeout > 0 {
                        let timeoutSeconds = max(1.0, requestTimeout)
                        timeoutTask = Task { [weak self] in
                            do {
                                try await Task.sleep(for: .seconds(timeoutSeconds))
                            } catch {
                                return
                            }
                            self?.cancelTask(identifier: taskIdentifier, error: URLError(.timedOut))
                        }
                    } else {
                        timeoutTask = nil
                    }

                    let alreadyCancelled: Bool = state.withLock { current in
                        if Task.isCancelled {
                            current.cancelledTaskIDs.insert(taskIdentifier)
                            return true
                        }
                        current.activeTasks[taskIdentifier] = TaskEntry(
                            reqURL: reqURL,
                            respURL: respURL,
                            responseMirror: responseMirror,
                            task: uploadTask,
                            timeoutTask: timeoutTask,
                            headerContinuation: headerContinuation,
                            streamContinuation: streamContinuation,
                            hasResolvedHeader: false
                        )
                        return false
                    }
                    if alreadyCancelled {
                        timeoutTask?.cancel()
                        uploadTask.cancel()
                        responseMirror.close()
                        cleanupFiles(reqURL: reqURL, respURL: respURL)
                        streamContinuation.finish(throwing: URLError(.cancelled))
                        headerContinuation.resume(throwing: URLError(.cancelled))
                        return
                    }
                    uploadTask.resume()
                }
            } onCancel: { [weak self] in
                self?.cancelTask(identifier: taskIdentifier)
            }

            return (chunkStream, httpResponse)
        }

        // MARK: - URLSessionDataDelegate

        public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard !data.isEmpty else { return }
            let taskIdentifier = dataTask.taskIdentifier
            let httpResponse = dataTask.response as? HTTPURLResponse

            let action: ReceiveAction = state.withLock { current in
                if current.cancelledTaskIDs.contains(taskIdentifier) {
                    return .ignore
                }
                guard var entry = current.activeTasks[taskIdentifier] else {
                    return .orphan(taskDescription: dataTask.taskDescription)
                }
                var headerToResume: CheckedContinuation<HTTPURLResponse, any Error>?
                var timeoutToCancel: Task<Void, Never>?
                if !entry.hasResolvedHeader, httpResponse != nil {
                    entry.hasResolvedHeader = true
                    headerToResume = entry.headerContinuation
                    entry.headerContinuation = nil
                    timeoutToCancel = entry.timeoutTask
                    entry.timeoutTask = nil
                    current.activeTasks[taskIdentifier] = entry
                }
                return .active(
                    responseMirror: entry.responseMirror,
                    streamContinuation: entry.streamContinuation,
                    headerContinuation: headerToResume,
                    timeoutTask: timeoutToCancel,
                    httpResponse: httpResponse
                )
            }

            switch action {
            case .ignore:
                return
            case .active(
                let responseMirror, let streamContinuation, let headerContinuation, let timeoutTask, let response):
                timeoutTask?.cancel()
                if let headerContinuation, let response {
                    headerContinuation.resume(returning: response)
                }
                guard responseMirror.reserveBytes(data.count) else {
                    Log.network.error("后台响应超出大小上限，终止任务")
                    dataTask.cancel()
                    return
                }
                // 先推送至实时流消费者（优先保障 SSE 中间帧零磁盘 I/O 延迟渲染），再顺序写入后台续传镜像
                streamContinuation.yield(data)
                responseMirror.writeReserved(data)
            case .orphan(let taskDescription):
                if let parsed = Self.parseTaskDescription(taskDescription) {
                    if !appendOrphanResponseData(data, uploadID: parsed.uploadID) {
                        Log.network.error("孤立后台响应超出大小上限，终止任务")
                        dataTask.cancel()
                    }
                }
            }
        }

        public func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(
                URLSessionHTTPClient.sanitizedRedirectRequest(
                    originalRequest: task.originalRequest,
                    response: response,
                    proposedRequest: request
                )
            )
        }

        public func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didCompleteWithError error: (any Error)?
        ) {
            let taskIdentifier = task.taskIdentifier
            let action: CompletionAction = state.withLock { current in
                if current.cancelledTaskIDs.remove(taskIdentifier) != nil {
                    let removed = current.activeTasks.removeValue(forKey: taskIdentifier)
                    return .cancelled(removed)
                }
                if let entry = current.activeTasks.removeValue(forKey: taskIdentifier) {
                    return .active(entry)
                }
                return .orphan(taskDescription: task.taskDescription)
            }

            switch action {
            case .cancelled(let entry):
                if let entry {
                    entry.timeoutTask?.cancel()
                    entry.responseMirror.close()
                    cleanupFiles(reqURL: entry.reqURL, respURL: entry.respURL)
                    entry.headerContinuation?.resume(throwing: URLError(.cancelled))
                    entry.streamContinuation.finish(throwing: URLError(.cancelled))
                } else if let parsed = Self.parseTaskDescription(task.taskDescription) {
                    closeOrphanMirror(uploadID: parsed.uploadID)
                    cleanupFiles(
                        reqURL: uploadsDirectoryURL.appending(
                            path: "\(parsed.uploadID).req",
                            directoryHint: .notDirectory
                        ),
                        respURL: uploadsDirectoryURL.appending(
                            path: "\(parsed.uploadID).resp",
                            directoryHint: .notDirectory
                        )
                    )
                }

            case .active(let entry):
                entry.timeoutTask?.cancel()
                entry.responseMirror.close()
                cleanupFiles(reqURL: entry.reqURL, respURL: entry.respURL)
                if let error {
                    entry.headerContinuation?.resume(throwing: error)
                    entry.streamContinuation.finish(throwing: error)
                } else {
                    if let headerContinuation = entry.headerContinuation {
                        if let httpResponse = task.response as? HTTPURLResponse {
                            headerContinuation.resume(returning: httpResponse)
                        } else {
                            headerContinuation.resume(throwing: APIError.invalidResponse)
                        }
                    }
                    entry.streamContinuation.finish()
                }

            case .orphan(let taskDescription):
                processOrphanTaskCompletion(
                    taskDescription: taskDescription,
                    error: error,
                    httpResponse: task.response as? HTTPURLResponse
                )
            }
        }

        func processOrphanTaskCompletion(
            taskDescription: String?,
            error: (any Error)?,
            httpResponse: HTTPURLResponse?
        ) {
            guard let parsed = Self.parseTaskDescription(taskDescription) else {
                return
            }
            closeOrphanMirror(uploadID: parsed.uploadID)
            let reqURL = uploadsDirectoryURL.appending(
                path: "\(parsed.uploadID).req",
                directoryHint: .notDirectory
            )
            let respURL = uploadsDirectoryURL.appending(
                path: "\(parsed.uploadID).resp",
                directoryHint: .notDirectory
            )
            cleanupFile(at: reqURL)

            let responseFileSize = (try? respURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard error == nil,
                let httpResponse,
                responseFileSize > 0,
                responseFileSize <= Self.maxResponseBytes,
                let responseData = try? Data(contentsOf: respURL, options: .mappedIfSafe),
                !responseData.isEmpty
            else {
                cleanupFile(at: respURL)
                if let error {
                    let errorCode = (error as? URLError)?.code.rawValue
                    Log.network.notice(
                        "孤立后台任务失败: type=\(String(describing: type(of: error)), privacy: .public), code=\(errorCode ?? -1, privacy: .public)"
                    )
                }
                reportOrphanFailure(taskID: parsed.metadataTaskID)
                return
            }

            Log.network.notice(
                "收到孤立后台任务响应: status=\(httpResponse.statusCode, privacy: .public), bytes=\(responseData.count, privacy: .public)"
            )
            let callback: (@Sendable (String, Data, HTTPURLResponse) async -> Void)? = state.withLock { current in
                if let handler = current.onRecoveredResponse {
                    current.inFlightRecoveryCount += 1
                    return handler
                }
                current.pendingOrphanRecoveries.append(
                    OrphanRecovery(
                        taskID: parsed.metadataTaskID,
                        data: responseData,
                        response: httpResponse,
                        respURL: respURL
                    )
                )
                return nil
            }
            if let callback {
                Task { [weak self] in
                    await callback(parsed.metadataTaskID, responseData, httpResponse)
                    self?.cleanupFile(at: respURL)
                    self?.finishOneOrphanRecovery()
                }
            }
        }

        public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
            handleBackgroundEventsDidFinish()
        }

        func handleBackgroundEventsDidFinish() {
            let handlers: [@MainActor @Sendable () -> Void] = state.withLock { current in
                guard current.inFlightRecoveryCount == 0, current.pendingOrphanRecoveries.isEmpty else {
                    current.didFinishBackgroundEvents = true
                    return []
                }
                current.didFinishBackgroundEvents = false
                let pending = current.backgroundCompletionHandlers
                current.backgroundCompletionHandlers.removeAll()
                return pending
            }
            invokeBackgroundCompletionHandlers(handlers)
        }

        // MARK: - Private Helpers

        private func ensureSession() -> URLSession {
            sessionBox.withLock { existing in
                if let existing {
                    return existing
                }
                let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
                configuration.isDiscretionary = false
                configuration.sessionSendsLaunchEvents = true
                configuration.urlCache = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.httpCookieStorage = nil
                configuration.httpShouldSetCookies = false
                configuration.httpCookieAcceptPolicy = .never
                configuration.timeoutIntervalForRequest = 300
                configuration.timeoutIntervalForResource = 900

                let delegateQueue = OperationQueue()
                delegateQueue.maxConcurrentOperationCount = 1
                delegateQueue.name = "com.incohua.novelnative.bg-session-delegate"

                let created = URLSession(
                    configuration: configuration,
                    delegate: self,
                    delegateQueue: delegateQueue
                )
                existing = created
                return created
            }
        }

        private func finishOneOrphanRecovery() {
            let handlers: [@MainActor @Sendable () -> Void] = state.withLock { current in
                current.inFlightRecoveryCount = max(0, current.inFlightRecoveryCount - 1)
                guard current.inFlightRecoveryCount == 0,
                    current.pendingOrphanRecoveries.isEmpty,
                    current.didFinishBackgroundEvents
                else {
                    return []
                }
                current.didFinishBackgroundEvents = false
                let pending = current.backgroundCompletionHandlers
                current.backgroundCompletionHandlers.removeAll()
                return pending
            }
            invokeBackgroundCompletionHandlers(handlers)
        }

        private func reportOrphanFailure(taskID: String) {
            let handler: (@Sendable (String) -> Void)? = state.withLock { current in
                if let onOrphanFailure = current.onOrphanFailure {
                    return onOrphanFailure
                }
                current.pendingOrphanFailures.append(taskID)
                return nil
            }
            handler?(taskID)
        }

        private func invokeBackgroundCompletionHandlers(_ handlers: [@MainActor @Sendable () -> Void]) {
            guard !handlers.isEmpty else { return }
            Task { @MainActor in
                for handler in handlers {
                    handler()
                }
            }
        }

        private func cancelTask(identifier taskIdentifier: Int, error: any Error = URLError(.cancelled)) {
            let entry: TaskEntry? = state.withLock { current in
                guard let removed = current.activeTasks.removeValue(forKey: taskIdentifier) else {
                    return nil
                }
                current.cancelledTaskIDs.insert(taskIdentifier)
                return removed
            }
            guard let entry else { return }
            entry.timeoutTask?.cancel()
            entry.task.cancel()
            entry.responseMirror.close()
            cleanupFiles(reqURL: entry.reqURL, respURL: entry.respURL)
            entry.headerContinuation?.resume(throwing: error)
            entry.streamContinuation.finish(throwing: error)
        }

        private func writeUploadFile(for request: URLRequest, to reqURL: URL) throws {
            let bodyData = request.httpBody ?? Data()
            try bodyData.write(to: reqURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }

        private func ensureUploadsDirectoryExists() throws {
            try FileManager.default.createDirectory(at: uploadsDirectoryURL, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: uploadsDirectoryURL.path(percentEncoded: false)
            )
            var mutableDirectory = uploadsDirectoryURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableDirectory.setResourceValues(values)
        }

        private func openResponseMirrorFile(at url: URL, seekToEndIfExists: Bool = false) -> ResponseMirrorFile {
            let path = url.path(percentEncoded: false)
            let fileManager = FileManager.default
            do {
                if seekToEndIfExists, fileManager.fileExists(atPath: path) {
                    let handle = try FileHandle(forWritingTo: url)
                    let endOffset = try handle.seekToEnd()
                    let initialBytes = Int(min(endOffset, UInt64(Self.maxResponseBytes) + 1))
                    return ResponseMirrorFile(handle: handle, initialBytes: initialBytes)
                }
                let created = fileManager.createFile(
                    atPath: path,
                    contents: nil,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
                )
                if !created {
                    Log.storage.error("创建后台响应分片缓存文件失败")
                    return ResponseMirrorFile(handle: nil)
                }
                let handle = try FileHandle(forWritingTo: url)
                return ResponseMirrorFile(handle: handle)
            } catch {
                Log.storage.error("打开后台响应分片缓存句柄失败: \(String(describing: type(of: error)), privacy: .public)")
                return ResponseMirrorFile(handle: nil)
            }
        }

        @discardableResult
        private func appendOrphanResponseData(_ data: Data, uploadID: String) -> Bool {
            let existingMirror = state.withLock { $0.orphanMirrors[uploadID] }
            if let existingMirror {
                return existingMirror.write(data)
            }

            do {
                try ensureUploadsDirectoryExists()
            } catch {
                Log.storage.error("创建后台孤立响应缓存目录失败: \(String(describing: type(of: error)), privacy: .public)")
                return false
            }

            let respURL = uploadsDirectoryURL.appending(
                path: "\(uploadID).resp",
                directoryHint: .notDirectory
            )
            let opened = openResponseMirrorFile(at: respURL, seekToEndIfExists: true)
            let mirrorToUse: ResponseMirrorFile = state.withLock { current in
                if let alreadyOpened = current.orphanMirrors[uploadID] {
                    return alreadyOpened
                }
                current.orphanMirrors[uploadID] = opened
                return opened
            }
            if mirrorToUse !== opened {
                opened.close()
            }
            return mirrorToUse.write(data)
        }

        private func closeOrphanMirror(uploadID: String) {
            let mirror = state.withLock { $0.orphanMirrors.removeValue(forKey: uploadID) }
            mirror?.close()
        }

        private func cleanupFiles(reqURL: URL, respURL: URL) {
            cleanupFile(at: reqURL)
            cleanupFile(at: respURL)
        }

        private func cleanupFile(at url: URL) {
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path(percentEncoded: false)) {
                try? fm.removeItem(at: url)
            }
        }

        private static func isSafeUploadIdentifier(_ value: String) -> Bool {
            guard !value.isEmpty, value.count <= 128 else { return false }
            return value.utf8.allSatisfy { byte in
                (byte >= 0x30 && byte <= 0x39)
                    || (byte >= 0x41 && byte <= 0x5A)
                    || (byte >= 0x61 && byte <= 0x7A)
                    || byte == 0x2D
                    || byte == 0x5F
            }
        }

        private static func parseTaskDescription(_ description: String?) -> ParsedTaskDescription? {
            guard let description, !description.isEmpty else {
                return nil
            }
            let parts = description.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 {
                let metadataID = String(parts[0])
                let uploadID = String(parts[1])
                guard !metadataID.isEmpty, isSafeUploadIdentifier(uploadID) else { return nil }
                return ParsedTaskDescription(metadataTaskID: metadataID, uploadID: uploadID)
            }
            guard isSafeUploadIdentifier(description) else { return nil }
            return ParsedTaskDescription(metadataTaskID: description, uploadID: description)
        }
    }

    private final class ResponseMirrorFile: @unchecked Sendable {
        private struct MirrorState {
            var handle: FileHandle?
            var writtenBytes: Int
        }

        private let stateBox: Mutex<MirrorState>
        private let maxBytes: Int

        init(handle: FileHandle?, initialBytes: Int = 0, maxBytes: Int = BackgroundURLSessionTransport.maxResponseBytes)
        {
            self.stateBox = Mutex(MirrorState(handle: handle, writtenBytes: max(0, initialBytes)))
            self.maxBytes = maxBytes
        }

        deinit {
            close()
        }

        /// 原子检查并预留响应体积配额；超限时立即关闭文件句柄并返回 `false`。
        func reserveBytes(_ byteCount: Int) -> Bool {
            stateBox.withLock { state in
                guard state.writtenBytes + byteCount <= maxBytes else {
                    try? state.handle?.close()
                    state.handle = nil
                    return false
                }
                state.writtenBytes += byteCount
                return true
            }
        }

        /// 将已通过 `reserveBytes` 校验的数据块顺序写入镜像文件。
        func writeReserved(_ data: Data) {
            stateBox.withLock { state in
                guard let handle = state.handle else { return }
                do {
                    try handle.write(contentsOf: data)
                } catch {
                    Log.storage.error("写入后台响应分片缓存失败: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }

        @discardableResult
        func write(_ data: Data) -> Bool {
            guard reserveBytes(data.count) else { return false }
            writeReserved(data)
            return true
        }

        func close() {
            stateBox.withLock { state in
                try? state.handle?.close()
                state.handle = nil
            }
        }
    }

    private struct ParsedTaskDescription: Sendable {
        let metadataTaskID: String
        let uploadID: String
    }

    private struct OrphanRecovery: Sendable {
        let taskID: String
        let data: Data
        let response: HTTPURLResponse
        let respURL: URL
    }

    private struct TaskEntry: @unchecked Sendable {
        let reqURL: URL
        let respURL: URL
        let responseMirror: ResponseMirrorFile
        let task: URLSessionUploadTask
        var timeoutTask: Task<Void, Never>?
        var headerContinuation: CheckedContinuation<HTTPURLResponse, any Error>?
        let streamContinuation: AsyncThrowingStream<Data, any Error>.Continuation
        var hasResolvedHeader: Bool
    }

    private struct TransportState: @unchecked Sendable {
        var activeTasks: [Int: TaskEntry] = [:]
        var cancelledTaskIDs: Set<Int> = []
        var orphanMirrors: [String: ResponseMirrorFile] = [:]
        var backgroundCompletionHandlers: [@MainActor @Sendable () -> Void] = []
        var didFinishBackgroundEvents = false
        var inFlightRecoveryCount = 0
        var onRecoveredResponse: (@Sendable (String, Data, HTTPURLResponse) async -> Void)?
        var pendingOrphanRecoveries: [OrphanRecovery] = []
        var onOrphanFailure: (@Sendable (String) -> Void)?
        var pendingOrphanFailures: [String] = []
    }

    private enum ReceiveAction {
        case ignore
        case active(
            responseMirror: ResponseMirrorFile,
            streamContinuation: AsyncThrowingStream<Data, any Error>.Continuation,
            headerContinuation: CheckedContinuation<HTTPURLResponse, any Error>?,
            timeoutTask: Task<Void, Never>?,
            httpResponse: HTTPURLResponse?
        )
        case orphan(taskDescription: String?)
    }

    private enum CompletionAction {
        case cancelled(TaskEntry?)
        case active(TaskEntry)
        case orphan(taskDescription: String?)
    }
#endif
