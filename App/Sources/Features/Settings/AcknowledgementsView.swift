import SwiftUI

/// 开源组件与词库数据源致谢列表页。
struct AcknowledgementsView: View {
    var body: some View {
        List {
            Section("开源组件") {
                ForEach(AcknowledgementItem.openSourceLibraries) { item in
                    acknowledgementRow(for: item)
                }
            }

            Section("词库与数据源") {
                ForEach(AcknowledgementItem.tagDataSources) { item in
                    acknowledgementRow(for: item)
                }
            }
        }
        .settingsRegularContentWidth()
        .navigationTitle("开源许可与数据致谢")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func acknowledgementRow(for item: AcknowledgementItem) -> some View {
        NavigationLink {
            AcknowledgementDetailView(item: item)
        } label: {
            LabeledContent(item.name) {
                Text(item.licenseName)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    NavigationStack {
        AcknowledgementsView()
    }
}
