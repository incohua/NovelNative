import Foundation
import Testing

@testable import NovelCore

struct PendingGenerationRecoveryStoreTests {
    private static let samplePNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="

    private func makeTempStore() -> (PendingGenerationRecoveryStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(
            path: "PendingGenerationRecoveryStoreTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        return (PendingGenerationRecoveryStore(directoryURL: dir), dir)
    }

    @Test("持久化、读取、排序、删除与非法 taskID 路径穿越防护")
    func persistenceAndDeletionLifecycle() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let olderDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = Date(timeIntervalSince1970: 1_700_000_100)

        let older = PendingGenerationMetadata(
            taskID: "task-older",
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl, moon"),
            stylePresetPrompt: "painterly",
            isStreaming: true,
            createdAt: olderDate
        )
        let newer = PendingGenerationMetadata(
            taskID: "task-newer",
            params: ImageGenerationParams(model: .v5Full, prompt: "landscape, sunset"),
            stylePresetPrompt: nil,
            isStreaming: false,
            createdAt: newerDate
        )

        try store.save(older)
        try store.save(newer)

        #expect(store.load(taskID: "task-older") == older)
        #expect(store.load(taskID: "task-newer") == newer)
        #expect(store.loadAll() == [newer, older])

        store.remove(taskID: "task-older")
        #expect(store.load(taskID: "task-older") == nil)
        #expect(store.loadAll() == [newer])

        // 幂等删除不存在的 ID 不崩溃
        store.remove(taskID: "non-existent")

        // 拒绝包含路径穿越字符的 taskID
        let invalid = PendingGenerationMetadata(
            taskID: "../escape",
            params: ImageGenerationParams(prompt: "test"),
            isStreaming: false
        )
        #expect(throws: (any Error).self) {
            try store.save(invalid)
        }
        #expect(store.load(taskID: "../escape") == nil)
    }

    @Test("按有效期清理过期与损坏的元数据文件，并保留未过期记录")
    func prunesExpiredAndCorruptedEntries() throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_700_010_000)
        let expired = PendingGenerationMetadata(
            taskID: "expired-task",
            params: ImageGenerationParams(prompt: "old"),
            isStreaming: true,
            createdAt: now.addingTimeInterval(-7_200)
        )
        let fresh = PendingGenerationMetadata(
            taskID: "fresh-task",
            params: ImageGenerationParams(prompt: "fresh"),
            isStreaming: false,
            createdAt: now.addingTimeInterval(-60)
        )

        try store.save(expired)
        try store.save(fresh)

        let corruptedURL = dir.appending(path: "corrupted.meta.json", directoryHint: .notDirectory)
        try Data("not-valid-json".utf8).write(to: corruptedURL)

        store.pruneExpired(maxAge: 3_600, now: now)

        #expect(store.load(taskID: "expired-task") == nil)
        #expect(store.load(taskID: "fresh-task") == fresh)
        #expect(!FileManager.default.fileExists(atPath: corruptedURL.path(percentEncoded: false)))
    }

    @Test("流式恢复解码仅提取 final 帧并按 sampleIndex 排序，透传服务端 SSE 错误帧")
    func decodesStreamingSSERecoveryPayload() async throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let secondPNG = pngData + Data([0x01])
        let secondBase64 = secondPNG.base64EncodedString()

        let sseText = """
            event: newImage
            data: {"event_type":"intermediate","samp_ix":0,"step_ix":4,"gen_id":"g1","image":"\(Self.samplePNGBase64)"}

            event: newImage
            data: {"event_type":"final","samp_ix":1,"step_ix":28,"gen_id":"g1","image":"\(secondBase64)"}

            event: newImage
            data: {"event_type":"final","samp_ix":0,"step_ix":28,"gen_id":"g1","image":"\(Self.samplePNGBase64)"}

            """

        let images = try await store.decodeRecoveredImages(from: Data(sseText.utf8), isStreaming: true)
        #expect(images.count == 2)
        #expect(images[0].index == 0)
        #expect(images[0].data == pngData)
        #expect(images[0].format == .png)
        #expect(images[1].index == 1)
        #expect(images[1].data == secondPNG)

        let errorSSE = "data: {\"event_type\":\"error\",\"statusCode\":402,\"message\":\"No credits\"}\n\n"
        await #expect(throws: APIError.insufficientCredits(message: "No credits")) {
            _ = try await store.decodeRecoveredImages(from: Data(errorSSE.utf8), isStreaming: true)
        }

        // 中间帧即使包含损坏 Base64，finalOnly 模式也会直接跳过不解码
        let skippedIntermediateSSE = """
            data: {"event_type":"intermediate","samp_ix":0,"step_ix":2,"gen_id":"g2","image":"***ignored***"}

            data: {"event_type":"final","samp_ix":0,"step_ix":28,"gen_id":"g2","image":"\(Self.samplePNGBase64)"}
            """
        let recovered = try await store.decodeRecoveredImages(
            from: Data(skippedIntermediateSSE.utf8),
            isStreaming: true
        )
        #expect(recovered.count == 1)
        #expect(recovered[0].data == pngData)
    }

    @Test("非流式恢复解码支持 ZIP 归档、裸 PNG 与 JSON Base64 响应")
    func decodesNonStreamingRecoveryPayloads() async throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let zipData = try TestZipBuilder.build(entries: [
            (name: "image_0.png", data: pngData, method: 8)
        ])

        let zipImages = try await store.decodeRecoveredImages(from: zipData, isStreaming: false)
        #expect(zipImages.count == 1)
        #expect(zipImages[0].data == pngData)
        #expect(zipImages[0].format == .png)

        let rawImages = try await store.decodeRecoveredImages(from: pngData, isStreaming: false)
        #expect(rawImages.count == 1)
        #expect(rawImages[0].data == pngData)

        let jsonPayload = Data("{\"images\":[{\"image\":\"\(Self.samplePNGBase64)\",\"seed\":12345}]}".utf8)
        let jsonImages = try await store.decodeRecoveredImages(from: jsonPayload, isStreaming: false)
        #expect(jsonImages.count == 1)
        #expect(jsonImages[0].seed == 12_345)
    }

    @Test("withTaskID 在异步作用域内正确透传 TaskLocal 并保留 typed throws")
    func propagatesTaskLocalIDAndTypedError() async throws {
        #expect(PendingGenerationRecoveryStore.currentTaskID == nil)

        let captured = try await PendingGenerationRecoveryStore.withTaskID("task-xyz") { () async throws(APIError) in
            try? await Task.sleep(for: .milliseconds(1))
            return PendingGenerationRecoveryStore.currentTaskID
        }
        #expect(captured == "task-xyz")
        #expect(PendingGenerationRecoveryStore.currentTaskID == nil)

        await #expect(throws: APIError.unauthorized) {
            try await PendingGenerationRecoveryStore.withTaskID("task-err") { () async throws(APIError) -> Void in
                throw .unauthorized
            }
        }
    }

    @Test("默认恢复目录位于 Application Support 且元数据兼容 serverID 与历史缺省字段")
    func defaultDirectoryAndServerIDBackwardCompatibility() throws {
        let defaultPath = PendingGenerationRecoveryStore.defaultDirectoryURL.path(percentEncoded: false)
        #expect(defaultPath.contains("Application Support"))
        #expect(!defaultPath.contains("/Caches/"))

        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let customServerID = UUID()
        let customRecipeID = UUID()
        let withServer = PendingGenerationMetadata(
            taskID: "with-server",
            params: ImageGenerationParams(model: .v45Full, prompt: "1girl"),
            stylePresetID: customRecipeID,
            stylePresetName: "水彩",
            stylePresetPrompt: "watercolor",
            isStreaming: false,
            serverID: customServerID
        )
        try store.save(withServer)
        let reloaded = try #require(store.load(taskID: "with-server"))
        #expect(reloaded.serverID == customServerID)
        #expect(reloaded.stylePresetID == customRecipeID)
        #expect(reloaded.stylePresetName == "水彩")

        // 模拟老版本磁盘 JSON（不含 serverID / stylePresetID / stylePresetName 键）应可向后兼容解码
        let encoded = try JSONEncoder().encode(withServer)
        var rawObj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        rawObj.removeValue(forKey: "serverID")
        rawObj.removeValue(forKey: "stylePresetID")
        rawObj.removeValue(forKey: "stylePresetName")
        let legacyData = try JSONSerialization.data(withJSONObject: rawObj)
        let decodedLegacy = try JSONDecoder().decode(PendingGenerationMetadata.self, from: legacyData)
        #expect(decodedLegacy.serverID == nil)
        #expect(decodedLegacy.stylePresetID == nil)
        #expect(decodedLegacy.stylePresetName == nil)
        #expect(decodedLegacy.taskID == "with-server")
    }

    @Test("后台恢复解码支持拉取外链 URL JSON（含流式降级路径）")
    func decodesRemoteImageURLsDuringRecovery() async throws {
        let (store, dir) = makeTempStore()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
        let remotePayload = Data(
            #"{"data":[{"url":"https://cdn.example.com/recovered.png"}]}"#.utf8
        )

        let images = try await store.decodeRecoveredImages(
            from: remotePayload,
            isStreaming: true,
            remoteImageFetcher: { url in
                #expect(url.absoluteString == "https://cdn.example.com/recovered.png")
                return pngData
            }
        )
        #expect(images.count == 1)
        #expect(images[0].data == pngData)
        #expect(images[0].format == .png)

        // 不提供 fetcher 时按原契约抛出 invalidResponse
        await #expect(throws: APIError.invalidResponse) {
            _ = try await store.decodeRecoveredImages(from: remotePayload, isStreaming: false)
        }
    }

    #if os(iOS)
        @Test("孤立后台恢复在未注册回调前阻塞系统完成闭包，延迟删 .resp 并在失败时通知清理")
        func backgroundTransportOrphanLifecycleAndDeferredCleanup() async throws {
            let dir = FileManager.default.temporaryDirectory.appending(
                path: "BGTransportTests-\(UUID().uuidString)",
                directoryHint: .isDirectory
            )
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }

            let identifier = "com.incohua.novelnative.test.\(UUID().uuidString)"
            let transport = BackgroundURLSessionTransport(identifier: identifier, uploadsDirectoryURL: dir)

            let uploadID = "upload-1"
            let reqURL = dir.appending(path: "\(uploadID).req", directoryHint: .notDirectory)
            let respURL = dir.appending(path: "\(uploadID).resp", directoryHint: .notDirectory)
            let pngData = try #require(Data(base64Encoded: Self.samplePNGBase64))
            try Data("req".utf8).write(to: reqURL)
            try pngData.write(to: respURL)

            let response = try #require(
                HTTPURLResponse(
                    url: URL(string: "https://image.novelai.net/ai/generate-image")!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )
            )

            // 1. 系统先下发孤立响应与 didFinishEvents，但此时 App 尚未挂载 onRecoveredResponse
            let completionCalled = LockFlag()
            transport.registerBackgroundEventsCompletionHandler(
                {
                    completionCalled.set()
                },
                forIdentifier: identifier
            )
            transport.processOrphanTaskCompletion(
                taskDescription: "meta-1|\(uploadID)",
                error: nil,
                httpResponse: response
            )
            // .req 立刻清理，但 .resp 必须保留直到恢复回调消费完成
            #expect(!FileManager.default.fileExists(atPath: reqURL.path(percentEncoded: false)))
            #expect(FileManager.default.fileExists(atPath: respURL.path(percentEncoded: false)))

            transport.handleBackgroundEventsDidFinish()
            try await Task.sleep(for: .milliseconds(20))
            // 因为 pendingOrphanRecoveries 非空，系统 completionHandler 必须被挂起
            #expect(!completionCalled.value)

            // 2. 随后 App 挂载 onRecoveredResponse，消费完成后才删 .resp 并放行 completionHandler
            let respExistedDuringCallback = LockFlag()
            transport.onRecoveredResponse = { taskID, data, _ in
                #expect(taskID == "meta-1")
                #expect(data == pngData)
                if FileManager.default.fileExists(atPath: respURL.path(percentEncoded: false)) {
                    respExistedDuringCallback.set()
                }
                try? await Task.sleep(for: .milliseconds(20))
            }

            for _ in 0..<40 {
                if completionCalled.value
                    && !FileManager.default.fileExists(atPath: respURL.path(percentEncoded: false))
                {
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(respExistedDuringCallback.value)
            #expect(!FileManager.default.fileExists(atPath: respURL.path(percentEncoded: false)))
            #expect(completionCalled.value)

            // 3. 失败的孤立任务应触发 onOrphanFailure 清理元数据
            let failedTaskID = LockString()
            transport.onOrphanFailure = { taskID in
                failedTaskID.set(taskID)
            }
            transport.processOrphanTaskCompletion(
                taskDescription: "meta-failed|upload-2",
                error: URLError(.networkConnectionLost),
                httpResponse: nil
            )
            #expect(failedTaskID.value == "meta-failed")
        }

        @Test("URLSessionHTTPClient 仅在绑定恢复任务 ID 时才路由至后台上传传输")
        func httpClientRoutesToBackgroundOnlyWithRecoveryTaskID() async throws {
            let client = URLSessionHTTPClient()
            var post = URLRequest(url: URL(string: "https://image.novelai.net/ai/generate-image")!)
            post.httpMethod = "POST"
            post.httpBody = Data(#"{"input":"1girl"}"#.utf8)

            // 未绑定 recovery taskID（如 encode-vibe / 普通 POST）不得误走后台通道
            #expect(!client.shouldRouteToBackgroundTransport(post))

            // 绑定 withTaskID 的付费生图请求才走后台通道
            let routedInsideScope = await PendingGenerationRecoveryStore.withTaskID("paid-task-1") {
                client.shouldRouteToBackgroundTransport(post)
            }
            #expect(routedInsideScope)
        }
    #endif
}

#if os(iOS)
    import Synchronization

    private final class LockFlag: Sendable {
        private let box = Mutex(false)
        var value: Bool { box.withLock { $0 } }
        func set() { box.withLock { $0 = true } }
    }

    private final class LockString: Sendable {
        private let box = Mutex<String?>(nil)
        var value: String? { box.withLock { $0 } }
        func set(_ newValue: String) { box.withLock { $0 = newValue } }
    }
#endif
