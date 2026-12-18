import Foundation
import NovelCore
import Testing

@testable import NovelNative

@MainActor
struct DiagnosticsReportBuilderTests {
    @Test("脱敏清洗规则剥离 Token、API Key、鉴权头、密钥查询参数与私有中转域名，同时保留白名单公共域名")
    func redactMasksSecretsAndPrivateHostsWhileKeepingPublicHosts() {
        let novelToken = "pst-" + "abc123XYZ_987"
        let openAIKey = "sk-" + "1234567890abcdef"
        let sample = """
            token=\(novelToken)
            key=\(openAIKey)
            Authorization: Bearer secret-header-token-value
            private=https://my-private-relay.example.com/v1/images?token=xyz
            baidu=https://fanyi-api.baidu.com/api/trans/vip/translate?q=cat&appid=12345&sign=deadbeef
            publicNai=https://image.novelai.net/ai/generate-image
            publicNaiQuery=https://image.novelai.net/ai/generate-image?token=\(novelToken)
            publicDanbooru=https://danbooru.donmai.us/tags.json
            """

        let cleaned = DiagnosticsReportBuilder.redact(sample)

        #expect(!cleaned.contains(novelToken))
        #expect(!cleaned.contains(openAIKey))
        #expect(!cleaned.contains("secret-header-token-value"))
        #expect(!cleaned.contains("my-private-relay.example.com"))
        #expect(!cleaned.contains("token=xyz"))
        #expect(!cleaned.contains("12345"))
        #expect(!cleaned.contains("deadbeef"))
        #expect(!cleaned.contains("[REDACTED_URL]]"))

        #expect(cleaned.contains("[REDACTED_TOKEN]"))
        #expect(cleaned.contains("[REDACTED_KEY]"))
        #expect(cleaned.contains("[REDACTED_URL]"))
        #expect(cleaned.contains("publicNai=https://image.novelai.net/ai/generate-image\n"))
        #expect(cleaned.contains("publicNaiQuery=https://image.novelai.net/ai/generate-image?token=[REDACTED]"))
        #expect(cleaned.contains("https://danbooru.donmai.us/tags.json"))
    }

    @Test("脱敏清洗规则覆盖白名单 URL 任意查询词、x-api-key、JSON 凭据字段与 JWT")
    func redactMasksPromptsQueryValuesJSONSecretsAndJWT() {
        let fakeJWT = "eyJhbGciOiJIUzI1NiJ9." + "eyJzdWIiOiJ1c2VyMTIzIn0." + "signaturePayloadValue123"
        let sample = """
            suggest=https://image.novelai.net/ai/generate-image/suggest-tags?model=nai-diffusion-4-5-full&prompt=secret_private_prompt
            danbooru=https://danbooru.donmai.us/tags.json?search[name_matches]=hidden_tag*
            x-api-key: custom-relay-secret-999
            {"api_key":"json-secret-value","token":"json-token-value"}
            jwt=\(fakeJWT)
            """

        let cleaned = DiagnosticsReportBuilder.redact(sample)

        #expect(!cleaned.contains("secret_private_prompt"))
        #expect(!cleaned.contains("hidden_tag"))
        #expect(!cleaned.contains("custom-relay-secret-999"))
        #expect(!cleaned.contains("json-secret-value"))
        #expect(!cleaned.contains("json-token-value"))
        #expect(!cleaned.contains(fakeJWT))
        #expect(cleaned.contains("prompt=[REDACTED]"))
        #expect(cleaned.contains("search[name_matches]=[REDACTED]"))
        #expect(cleaned.contains("[REDACTED_JWT]"))
    }

    @Test("受限安全作用域文件读取拒绝非 file:// URL 与超体积大文件，避免 OOM")
    func boundedSecurityScopedFileReadEnforcesFileSchemeAndSizeLimit() throws {
        let remoteURL = try #require(URL(string: "https://example.com/file.png"))
        #expect(throws: ImageMetadataImportLoader.BoundedFileReadError.unreadableFile) {
            _ = try ImageMetadataImportLoader.readSecurityScopedFile(from: remoteURL, maxBytes: 1024)
        }

        let tempFile = FileManager.default.temporaryDirectory
            .appending(path: "bounded-read-\(UUID().uuidString).bin")
        try Data(repeating: 0x41, count: 2048).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        #expect(throws: ImageMetadataImportLoader.BoundedFileReadError.fileTooLarge) {
            _ = try ImageMetadataImportLoader.readSecurityScopedFile(from: tempFile, maxBytes: 1024)
        }

        let okData = try ImageMetadataImportLoader.readSecurityScopedFile(from: tempFile, maxBytes: 4096)
        #expect(okData.count == 2048)
    }

    @Test("诊断报告拼装包含环境信息、MetricKit 摘要与日志，且不泄露敏感信息")
    func buildReportIncludesStructuredSectionsAndRedactsInputs() {
        let secretToken = "pst-" + "hidden999"
        let environment = FeedbackURLBuilder.Environment(
            appVersion: "0.2.0 (2)",
            iosVersion: "26.2",
            deviceIdentifier: "iPhone17,1",
            channel: .githubReleaseIPA,
            endpointType: .customNovelAI
        )
        let summaries = [
            MetricKitDiagnosticSummary(
                timestamp: Date(timeIntervalSince1970: 1_760_000_000),
                appVersion: "0.2.0 (2)",
                crashCount: 1,
                hangCount: 2,
                cpuExceptionCount: 0,
                diskWriteExceptionCount: 0,
                callStackSummary: "https://private-relay.example.com/trace \(secretToken)"
            )
        ]
        let logs = [
            "[2026-12-04T09:00:00Z] [network] 非 2xx 响应 \(secretToken) https://private-relay.example.com/ai/generate"
        ]

        let report = DiagnosticsReportBuilder.buildReport(
            environment: environment,
            metricSummaries: summaries,
            logLines: logs,
            localeIdentifier: "zh_CN",
            generatedAt: Date(timeIntervalSince1970: 1_760_001_000)
        )

        #expect(report.contains("App Version: 0.2.0 (2)"))
        #expect(report.contains("iOS Version: 26.2"))
        #expect(report.contains("Device: iPhone17,1"))
        #expect(report.contains("Endpoint Type: Custom (NovelAI-compatible)"))
        #expect(report.contains("[MetricKit Diagnostics (1)]"))
        #expect(report.contains("crashes=1 hangs=2"))
        #expect(report.contains("[Recent App Logs (1)]"))
        #expect(!report.contains(secretToken))
        #expect(!report.contains("private-relay.example.com"))
    }

    @Test("MetricKitDiagnosticsCollector 在自定义存储路径下默认返回空摘要且重复启动安全")
    func metricKitCollectorHandlesEmptyStorageAndIdempotentStart() {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "metrickit-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileURL = tempDir.appending(path: "metrickit_summaries.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let collector = MetricKitDiagnosticsCollector(storageFileURL: fileURL)
        collector.start()
        collector.start()
        #expect(collector.recentSummaries().isEmpty)
    }

    @Test("MetricKitDiagnosticsCollector 跨重启使用 ISO8601 解码已落盘的诊断摘要")
    func metricKitCollectorReloadsISO8601PersistedSummaries() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "metrickit-iso-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let fileURL = tempDir.appending(path: "metrickit_summaries.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let expected = MetricKitDiagnosticSummary(
            timestamp: Date(timeIntervalSince1970: 1_760_000_000),
            appVersion: "0.2.0 (2)",
            crashCount: 2,
            hangCount: 1,
            cpuExceptionCount: 0,
            diskWriteExceptionCount: 0,
            callStackSummary: "frame0"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode([expected]).write(to: fileURL, options: .atomic)

        let collector = MetricKitDiagnosticsCollector(storageFileURL: fileURL)
        #expect(collector.recentSummaries() == [expected])
    }

    @Test("MetricKitDiagnosticsCollector 滚动保留最多 5 份本地诊断摘要并由 DiagnosticsReportBuilder 安全汇总计数")
    func metricKitCollectorRetainsLatestFiveAndIntegratesWithReport() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "local-diagnostics-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileURL = tempDir.appending(path: "metrickit_summaries.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let collector = MetricKitDiagnosticsCollector(storageFileURL: fileURL)
        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        for index in 0..<7 {
            let summary = MetricKitDiagnosticSummary(
                timestamp: baseDate.addingTimeInterval(Double(index * 60)),
                appVersion: "0.2.0 (2)",
                crashCount: index.isMultiple(of: 2) ? 1 : 0,
                hangCount: index.isMultiple(of: 2) ? 0 : 2,
                cpuExceptionCount: 0,
                diskWriteExceptionCount: 0,
                callStackSummary: "frame\(index)"
            )
            collector.recordSummaries([summary])
        }

        // 验证跨实例重启懒加载同样精确只保留最近 5 份
        let reloaded = MetricKitDiagnosticsCollector(storageFileURL: fileURL)
        let retained = reloaded.recentSummaries()
        #expect(retained.count == 5)
        // 仅保留最近 5 份（index 2, 3, 4, 5, 6）：crashCount = 1+0+1+0+1 = 3, hangCount = 0+2+0+2+0 = 4
        let counts = reloaded.storedReportCounts()
        #expect(counts.summaryCount == 5)
        #expect(counts.crashCount == 3)
        #expect(counts.hangCount == 4)

        let environment = FeedbackURLBuilder.Environment(
            appVersion: "0.2.0 (2)",
            iosVersion: "26.2",
            deviceIdentifier: "iPhone17,1",
            channel: .githubReleaseIPA,
            endpointType: .customNovelAI
        )
        let report = DiagnosticsReportBuilder.buildReport(
            environment: environment,
            metricSummaries: retained,
            logLines: [],
            reportCounts: counts,
            localeIdentifier: "zh_CN",
            generatedAt: baseDate.addingTimeInterval(600)
        )
        #expect(report.contains("Local Captured Reports: summaries=5 crashes=3 hangs=4"))
    }
}
