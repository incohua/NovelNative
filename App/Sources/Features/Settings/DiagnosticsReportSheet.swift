import NovelCore
import SwiftUI
import UIKit

/// 设置 -> 关于 -> 导出脱敏诊断报告半屏页：在后台整理脱敏摘要后提供复制与系统分享。
struct DiagnosticsReportSheet: View {
    let activeProfile: ServerProfile

    @Environment(\.dismiss) private var dismiss
    @State private var reportText: String?
    @State private var isCopied = false
    @State private var copyFeedbackCount = 0
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if let reportText {
                    ScrollView {
                        Text(reportText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在整理脱敏诊断信息…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("脱敏诊断报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }

                if let reportText {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(action: copyReport) {
                            Label(
                                isCopied ? "已复制" : "复制",
                                systemImage: isCopied ? AppSymbols.copied : AppSymbols.copy
                            )
                        }
                        .sensoryFeedback(.success, trigger: copyFeedbackCount)

                        ShareLink(
                            item: reportText,
                            preview: SharePreview("NovelNative Diagnostics")
                        ) {
                            Label("分享", systemImage: AppSymbols.share)
                        }
                    }
                }
            }
        }
        .task {
            let environment = FeedbackURLBuilder.Environment.current(for: activeProfile)
            let generated = await Self.collectReportOffMain(environment: environment)
            reportText = generated
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
        .presentationSizing(.form)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @concurrent
    private static func collectReportOffMain(
        environment: FeedbackURLBuilder.Environment
    ) async -> String {
        let summaries = MetricKitDiagnosticsCollector.shared.recentSummaries()
        let reportCounts = MetricKitDiagnosticsCollector.shared.storedReportCounts()
        let logs = DiagnosticsReportBuilder.fetchRecentSanitizedLogs()
        return DiagnosticsReportBuilder.buildReport(
            environment: environment,
            metricSummaries: summaries,
            logLines: logs,
            reportCounts: reportCounts
        )
    }

    private func copyReport() {
        guard let reportText else { return }
        UIPasteboard.general.string = reportText
        copyFeedbackCount += 1
        isCopied = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            isCopied = false
        }
    }
}

#if DEBUG
    #Preview {
        DiagnosticsReportSheet(activeProfile: .official)
    }
#endif
