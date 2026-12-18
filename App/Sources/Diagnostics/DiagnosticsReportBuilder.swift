import Foundation
import NovelCore
import OSLog

/// 组装面向 Issue 反馈的纯文本脱敏诊断报告，严格剔除 API Token、鉴权头、私有中转域名与密钥查询参数。
nonisolated enum DiagnosticsReportBuilder {
    private static let allowedPublicHosts: Set<String> = [
        "novelai.net",
        "image.novelai.net",
        "api.novelai.net",
        "danbooru.donmai.us",
    ]

    /// 对任意日志或堆栈文本执行多级脱敏清洗。
    static func redact(_ text: String) -> String {
        var result = text

        // 1. 清除 Authorization / Bearer / Basic / x-api-key 凭据头
        if let authRegex = try? NSRegularExpression(
            pattern: #"(?i)((?:authorization|x-api-key|api-key)\s*[:=]\s*(?:bearer\s+|basic\s+)?|bearer\s+)[^\s,;"]+"#
        ) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = authRegex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }

        // 1b. 清除 JSON 键值对形式的密钥/凭据字段
        if let jsonSecretRegex = try? NSRegularExpression(
            pattern:
                #"(?i)("(?:api_?key|access_?token|refresh_?token|token|secret|password|authorization)"\s*:\s*")[^"]+(")"#
        ) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = jsonSecretRegex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: "$1[REDACTED]$2"
            )
        }

        // 2. 先清除白名单之外的自定义服务端 URL（连同路径与查询参数一并剥离，避免部分匹配残留）
        result = result.replacing(#/https?://[^\s\)\]"'<>]+/#) { match in
            let rawURL = String(match.0)
            guard let components = URLComponents(string: rawURL),
                let host = components.host?.lowercased(),
                allowedPublicHosts.contains(host)
            else {
                return "[REDACTED_URL]"
            }
            return rawURL
        }

        // 3. 清除剩余白名单 URL 中全部查询参数的值（覆盖 token/api_key/prompt/q/search[...] 等一切查询值）
        if let queryValueRegex = try? NSRegularExpression(
            pattern: #"([?&][^=&\s\)\"'<>]+=)[^&#\s\)\]"'<>]+"#
        ) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = queryValueRegex.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: "$1[REDACTED]"
            )
        }

        // 4. 清除独立出现的 NovelAI Token、常见模型 API Key 与 JWT
        result = result.replacing(#/pst-[A-Za-z0-9_\-]{4,}/#) { _ in
            "[REDACTED_TOKEN]"
        }
        result = result.replacing(#/sk-[A-Za-z0-9_\-]{8,}/#) { _ in
            "[REDACTED_KEY]"
        }
        result = result.replacing(#/eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}/#) { _ in
            "[REDACTED_JWT]"
        }

        return result
    }

    /// 读取当前进程近期属于本应用子系统的 OSLog 条目，并逐条脱敏。失败时安全降级为空数组。
    static func fetchRecentSanitizedLogs(maxEntries: Int = 120, hours: TimeInterval = 12) -> [String] {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let sinceDate = Date.now.addingTimeInterval(-hours * 3600)
            let position = store.position(date: sinceDate)
            let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
            let entries = try store.getEntries(at: position, matching: predicate)

            let isoFormatter = ISO8601DateFormatter()
            isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

            var ringBuffer: [String] = []
            for entry in entries {
                guard let logEntry = entry as? OSLogEntryLog else { continue }
                let timestamp = isoFormatter.string(from: logEntry.date)
                let cleanedMessage = redact(logEntry.composedMessage)
                let line = "[\(timestamp)] [\(logEntry.category)] \(cleanedMessage)"
                ringBuffer.append(line)
                if ringBuffer.count > maxEntries {
                    ringBuffer.removeFirst(ringBuffer.count - maxEntries)
                }
            }
            return ringBuffer
        } catch {
            return []
        }
    }

    /// 组装完整的脱敏诊断文本报告。
    static func buildReport(
        environment: FeedbackURLBuilder.Environment,
        metricSummaries: [MetricKitDiagnosticSummary],
        logLines: [String],
        reportCounts: MetricKitDiagnosticsCollector.ReportCounts? = nil,
        localeIdentifier: String = Locale.current.identifier,
        generatedAt: Date = .now
    ) -> String {
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]

        var lines: [String] = []
        lines.append("=== NovelNative Sanitized Diagnostics ===")
        lines.append("Generated At: \(isoFormatter.string(from: generatedAt))")
        lines.append("")
        lines.append("[Environment]")
        lines.append("App Version: \(redact(environment.appVersion))")
        lines.append("iOS Version: \(redact(environment.iosVersion))")
        lines.append("Device: \(redact(environment.deviceIdentifier))")
        lines.append("Channel: \(environment.channel.rawValue)")
        lines.append("Endpoint Type: \(environment.endpointType.rawValue)")
        lines.append("Locale: \(redact(localeIdentifier))")
        lines.append("")
        lines.append("[MetricKit Diagnostics (\(metricSummaries.count))]")
        if let reportCounts {
            lines.append(
                "Local Captured Reports: summaries=\(reportCounts.summaryCount) "
                    + "crashes=\(reportCounts.crashCount) hangs=\(reportCounts.hangCount)"
            )
        }
        if metricSummaries.isEmpty {
            lines.append("None")
        } else {
            for (index, summary) in metricSummaries.enumerated() {
                let timeText = isoFormatter.string(from: summary.timestamp)
                lines.append(
                    "#\(index + 1) [\(timeText)] version=\(redact(summary.appVersion)) "
                        + "crashes=\(summary.crashCount) hangs=\(summary.hangCount) "
                        + "cpu=\(summary.cpuExceptionCount) disk=\(summary.diskWriteExceptionCount)"
                )
                if let stack = summary.callStackSummary, !stack.isEmpty {
                    lines.append("  stack: \(redact(stack))")
                }
            }
        }
        lines.append("")
        lines.append("[Recent App Logs (\(logLines.count))]")
        if logLines.isEmpty {
            lines.append("None")
        } else {
            for logLine in logLines {
                lines.append(redact(logLine))
            }
        }
        return lines.joined(separator: "\n")
    }
}
