import NovelCore
import SwiftUI
import UIKit

/// 设置 -> 关于页面，展示应用标识、版本号复制入口、反馈渠道、开源信息与合规条款。
struct AboutView: View {
    var activeProfile: ServerProfile = .official
    @State private var isVersionCopied = false
    @State private var copyFeedbackCount = 0
    @State private var copyResetTask: Task<Void, Never>?
    @State private var isShowingDiagnosticsSheet = false

    var body: some View {
        List {
            Section {
                headerContent
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 8, trailing: 0))

            Section("反馈与社区") {
                Link(destination: FeedbackURLBuilder.bugReportURL(for: activeProfile)) {
                    externalLinkRow(title: "报告问题", systemImage: AppSymbols.bug)
                }

                Link(destination: FeedbackURLBuilder.featureRequestURL()) {
                    externalLinkRow(title: "功能建议", systemImage: AppSymbols.featureRequest)
                }

                Link(destination: AppMetadata.discussionsURL) {
                    externalLinkRow(title: "社区讨论", systemImage: AppSymbols.discussions)
                }

                Button {
                    isShowingDiagnosticsSheet = true
                } label: {
                    Label("导出脱敏诊断报告", systemImage: AppSymbols.diagnostics)
                        .foregroundStyle(.primary)
                }
            }

            Section("项目") {
                LabeledContent("开源协议", value: AppMetadata.licenseName)

                Link(destination: AppMetadata.repositoryURL) {
                    externalLinkRow(title: "GitHub 仓库", systemImage: AppSymbols.repository)
                }

                NavigationLink {
                    AcknowledgementsView()
                } label: {
                    Label("开源许可与数据致谢", systemImage: AppSymbols.acknowledgements)
                }
            }

            Section("隐私与条款") {
                NavigationLink {
                    PrivacyNoticeView()
                } label: {
                    Label("隐私说明", systemImage: AppSymbols.privacy)
                }

                Link(destination: AppMetadata.novelAITermsURL) {
                    externalLinkRow(title: "NovelAI 服务条款", systemImage: AppSymbols.terms)
                }
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isShowingDiagnosticsSheet) {
            DiagnosticsReportSheet(activeProfile: activeProfile)
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    private var headerContent: some View {
        VStack(spacing: 10) {
            Image("AppIconPreview")
                .resizable()
                .scaledToFit()
                .frame(width: 80, height: 80)
                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                .accessibilityHidden(true)

            Text(AppMetadata.appName)
                .font(.title2.bold())
                .foregroundStyle(.primary)

            Button(action: copyVersionToPasteboard) {
                HStack(spacing: 6) {
                    Text("版本 \(AppMetadata.versionDisplay)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    Image(systemName: isVersionCopied ? AppSymbols.copied : AppSymbols.copy)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isVersionCopied ? Color.accentColor : Color(.tertiaryLabel))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.success, trigger: copyFeedbackCount)
            .accessibilityLabel("复制版本信息")
            .accessibilityValue(AppMetadata.versionDisplay)

            if let channel = AppMetadata.buildChannelLabel {
                Text(channel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: .capsule)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func externalLinkRow(title: LocalizedStringKey, systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.primary)
            Spacer()
            Image(systemName: AppSymbols.externalLink)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(.tertiaryLabel))
        }
    }

    private func copyVersionToPasteboard() {
        UIPasteboard.general.string = AppMetadata.copyableVersionText
        copyFeedbackCount += 1
        isVersionCopied = true
        copyResetTask?.cancel()
        copyResetTask = Task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            isVersionCopied = false
        }
    }
}

#Preview {
    NavigationStack {
        AboutView()
    }
}
