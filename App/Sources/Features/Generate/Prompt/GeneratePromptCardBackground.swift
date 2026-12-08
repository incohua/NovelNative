import SwiftUI

/// 输入卡片与编辑卡片共用的卡片背景（同一张卡片，高度在收起与展开之间变化）。
struct GeneratePromptCardBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 28, style: .continuous)
            .fill(Color(.secondarySystemGroupedBackground))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.5), lineWidth: 0.5)
            }
            .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.05), radius: 10, y: 2)
    }
}
