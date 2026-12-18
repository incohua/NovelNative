import SwiftUI

/// 简明隐私与第三方声明页，说明凭据存储、零遥测、网络直连与在线补全边界。
struct PrivacyNoticeView: View {
    var body: some View {
        List {
            Section("凭据与数据") {
                noticeRow(
                    title: "凭据仅存于系统钥匙串",
                    detail: "API Token 仅保存在设备系统钥匙串中，不写入日志，也不会上传至任何第三方统计服务。",
                    systemImage: AppSymbols.keychain
                )

                noticeRow(
                    title: "零遥测与分析收集",
                    detail: "本应用不集成广告、埋点分析或第三方追踪 SDK，不收集设备标识与使用行为数据。",
                    systemImage: AppSymbols.privacy
                )

                noticeRow(
                    title: "脱敏诊断报告",
                    detail: "仅在你主动导出时于本机整理系统崩溃摘要与近期脱敏日志，不含 API Token、私有地址或提示词原文，也不会自动上传。",
                    systemImage: AppSymbols.diagnostics
                )
            }

            Section("网络连接") {
                noticeRow(
                    title: "直连用户选定的服务端",
                    detail: "图像生成请求、参考图与提示词仅发送至你在设置中选定的官方或自定义服务端。",
                    systemImage: AppSymbols.networkDirect
                )

                noticeRow(
                    title: "AI 大模型与在线翻译",
                    detail: "仅在主动触发魔法提示词或在线翻译时，将当前文本发送至你选定的 LLM 接口或翻译服务（Google / Bing / 百度），密钥仅存于系统钥匙串。",
                    systemImage: AppSymbols.llmModel
                )

                noticeRow(
                    title: "Danbooru 在线补全",
                    detail: "开启后会将当前输入的标签片段发送至 danbooru.donmai.us 以获取公开标签补全，可随时在设置中关闭。",
                    systemImage: AppSymbols.onlineAutocomplete
                )

                noticeRow(
                    title: "可选词库数据包下载",
                    detail: "离线词库与共现预测包仅在你主动下载时从公开托管地址拉取，经 SHA-256 校验后保存在本机。",
                    systemImage: AppSymbols.downloadPack
                )
            }

            Section("声明") {
                noticeRow(
                    title: "非官方客户端",
                    detail: "NovelNative 是独立的开源第三方客户端，与 NovelAI（Anlatan）无隶属或官方合作关系。",
                    systemImage: AppSymbols.info
                )
            }
        }
        .settingsRegularContentWidth()
        .navigationTitle("隐私说明")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func noticeRow(
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        systemImage: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

#Preview {
    NavigationStack {
        PrivacyNoticeView()
    }
}
