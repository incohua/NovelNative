import Foundation
import MetricKit
import Synchronization

/// MetricKit 单次诊断载荷的脱敏摘要，不包含任何用户输入或凭据信息。
nonisolated struct MetricKitDiagnosticSummary: Codable, Equatable, Sendable {
    var timestamp: Date
    var appVersion: String
    var crashCount: Int
    var hangCount: Int
    var cpuExceptionCount: Int
    var diskWriteExceptionCount: Int
    var callStackSummary: String?
}

/// 采集系统 MetricKit 崩溃与卡顿诊断载荷并纯本地保留最近 5 份摘要（零网络上传），供用户在「关于」页按需导出脱敏报告。
nonisolated final class MetricKitDiagnosticsCollector: NSObject, MXMetricManagerSubscriber, Sendable {
    struct ReportCounts: Equatable, Sendable {
        var summaryCount: Int
        var crashCount: Int
        var hangCount: Int

        static let empty = ReportCounts(summaryCount: 0, crashCount: 0, hangCount: 0)
    }

    static let shared = MetricKitDiagnosticsCollector()

    private struct CollectorState: Sendable {
        var hasStarted = false
        var hasLoadedFromDisk = false
        var summaries: [MetricKitDiagnosticSummary] = []
    }

    private let state = Mutex(CollectorState())
    private let storageFileURL: URL?

    static let maxStoredSummaries = 5
    private static let maxCallStackSummaryLength = 600

    init(storageFileURL: URL? = MetricKitDiagnosticsCollector.defaultStorageFileURL()) {
        self.storageFileURL = storageFileURL
        super.init()
    }

    /// 幂等注册 MetricKit 订阅者；仅在生产 `dependencies.isLive` 路径调用，初始化阶段零同步磁盘读取。
    func start() {
        let shouldRegister = state.withLock { current -> Bool in
            guard !current.hasStarted else { return false }
            current.hasStarted = true
            return true
        }
        guard shouldRegister else { return }
        MXMetricManager.shared.add(self)
    }

    /// 返回最近保留的 MetricKit 脱敏诊断摘要（按接收先后倒序，首次访问时按需加载本地缓存）。
    func recentSummaries() -> [MetricKitDiagnosticSummary] {
        if let loaded = state.withLock({ $0.hasLoadedFromDisk ? $0.summaries : nil }) {
            return loaded
        }
        let diskSummaries = Self.loadPersistedSummaries(from: storageFileURL)
        return state.withLock { current in
            if !current.hasLoadedFromDisk {
                current.hasLoadedFromDisk = true
                if current.summaries.isEmpty {
                    current.summaries = diskSummaries
                } else {
                    var merged = current.summaries + diskSummaries
                    if merged.count > Self.maxStoredSummaries {
                        merged = Array(merged.prefix(Self.maxStoredSummaries))
                    }
                    current.summaries = merged
                }
            }
            return current.summaries
        }
    }

    /// 汇总本地已捕获崩溃与卡顿报告计数。
    func storedReportCounts() -> ReportCounts {
        let summaries = recentSummaries()
        guard !summaries.isEmpty else { return .empty }
        var totalCrashes = 0
        var totalHangs = 0
        for item in summaries {
            totalCrashes += item.crashCount
            totalHangs += item.hangCount
        }
        return ReportCounts(
            summaryCount: summaries.count,
            crashCount: totalCrashes,
            hangCount: totalHangs
        )
    }

    /// 将新收到的脱敏诊断摘要合入最近列表并滚动保留最多 5 份落盘。
    func recordSummaries(_ newSummaries: [MetricKitDiagnosticSummary]) {
        guard !newSummaries.isEmpty else { return }
        let existingDisk: [MetricKitDiagnosticSummary] =
            state.withLock({ $0.hasLoadedFromDisk })
            ? []
            : Self.loadPersistedSummaries(from: storageFileURL)

        let persisted = state.withLock { current -> [MetricKitDiagnosticSummary] in
            let base = current.hasLoadedFromDisk ? current.summaries : (current.summaries + existingDisk)
            current.hasLoadedFromDisk = true
            var merged = newSummaries + base
            if merged.count > Self.maxStoredSummaries {
                merged = Array(merged.prefix(Self.maxStoredSummaries))
            }
            current.summaries = merged
            return merged
        }
        Self.savePersistedSummaries(persisted, to: storageFileURL)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard !payloads.isEmpty else { return }
        recordSummaries(payloads.map(Self.summarizePayload))
    }

    private static func summarizePayload(_ payload: MXDiagnosticPayload) -> MetricKitDiagnosticSummary {
        let crashCount = payload.crashDiagnostics?.count ?? 0
        let hangCount = payload.hangDiagnostics?.count ?? 0
        let cpuCount = payload.cpuExceptionDiagnostics?.count ?? 0
        let diskCount = payload.diskWriteExceptionDiagnostics?.count ?? 0

        let appVersion =
            payload.crashDiagnostics?.first?.applicationVersion
            ?? payload.hangDiagnostics?.first?.applicationVersion
            ?? payload.cpuExceptionDiagnostics?.first?.applicationVersion
            ?? payload.diskWriteExceptionDiagnostics?.first?.applicationVersion
            ?? currentBundleVersionDisplay()

        var rawCallStackText: String?
        if let crashTreeData = payload.crashDiagnostics?.first?.callStackTree.jsonRepresentation(),
            let text = String(data: crashTreeData, encoding: .utf8),
            !text.isEmpty
        {
            rawCallStackText = text
        } else if let hangTreeData = payload.hangDiagnostics?.first?.callStackTree.jsonRepresentation(),
            let text = String(data: hangTreeData, encoding: .utf8),
            !text.isEmpty
        {
            rawCallStackText = text
        }

        let sanitizedStack = rawCallStackText.map { text -> String in
            let redacted = DiagnosticsReportBuilder.redact(text)
            if redacted.count <= maxCallStackSummaryLength {
                return redacted
            }
            return String(redacted.prefix(maxCallStackSummaryLength)) + "..."
        }

        return MetricKitDiagnosticSummary(
            timestamp: payload.timeStampEnd,
            appVersion: appVersion,
            crashCount: crashCount,
            hangCount: hangCount,
            cpuExceptionCount: cpuCount,
            diskWriteExceptionCount: diskCount,
            callStackSummary: sanitizedStack
        )
    }

    private static func currentBundleVersionDisplay() -> String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(short) (\(build))"
    }

    private static func defaultStorageFileURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "diagnostics", directoryHint: .isDirectory)
            .appending(path: "metrickit_summaries.json", directoryHint: .notDirectory)
    }

    private static func loadPersistedSummaries(from fileURL: URL?) -> [MetricKitDiagnosticSummary] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([MetricKitDiagnosticSummary].self, from: data)) ?? []
    }

    private static func savePersistedSummaries(_ summaries: [MetricKitDiagnosticSummary], to fileURL: URL?) {
        guard let fileURL else { return }
        let directoryURL = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(summaries)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var mutableURL = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
        } catch {
            // 诊断持久化失败不影响主流程运行。
        }
    }
}
