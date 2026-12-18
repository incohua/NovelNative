import SwiftUI

/// 单个开源组件或词库数据源的许可与来源详情页。
struct AcknowledgementDetailView: View {
    let item: AcknowledgementItem

    var body: some View {
        List {
            Section {
                LabeledContent("协议", value: item.licenseName)

                Link(destination: item.url) {
                    HStack {
                        Text("访问项目主页")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: AppSymbols.externalLink)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                }
            }

            Section("用途") {
                Text(item.summary)
                    .font(.body)
            }

            Section("许可与致谢说明") {
                Text(item.licenseText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .settingsRegularContentWidth()
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        if let first = AcknowledgementItem.openSourceLibraries.first {
            AcknowledgementDetailView(item: first)
        }
    }
}
