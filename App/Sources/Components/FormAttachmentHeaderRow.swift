import SwiftUI

/// 表单内附件卡片统一缩略图尺寸与圆角契约。
enum FormAttachmentMetrics {
    static let thumbnailWidth: CGFloat = 52
    static let thumbnailHeight: CGFloat = 68
    static let thumbnailCornerRadius: CGFloat = 10
}

/// 表单内附件卡片统一头行（缩略图 `52×68` r10 `.continuous` + 标题/预编码徽章 + 尾部控件）。
struct FormAttachmentHeaderRow<Thumbnail: View, Trailing: View>: View {
    let title: String
    var showsPreencodedBadge = false
    var isDimmed = false
    @ViewBuilder let thumbnail: () -> Thumbnail
    @ViewBuilder let trailing: () -> Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            thumbnail()
                .frame(width: FormAttachmentMetrics.thumbnailWidth, height: FormAttachmentMetrics.thumbnailHeight)
                .clipShape(.rect(cornerRadius: FormAttachmentMetrics.thumbnailCornerRadius, style: .continuous))
                .opacity(isDimmed ? 0.45 : 1.0)

            HStack(spacing: 6) {
                Text(title)
                    .font(.subheadline.bold())
                    .monospacedDigit()
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .foregroundStyle(isDimmed ? .secondary : .primary)
                    .lineLimit(1)

                if showsPreencodedBadge {
                    Image(systemName: AppSymbols.serverOfficial)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityLabel("已预编码")
                }
            }

            Spacer(minLength: 4)

            trailing()
        }
        .padding(.vertical, 2)
    }
}

/// 表单卡片头统一的 `28×28` 圆形灰底移除按钮（外扩命中区达到 ≥44pt HIG 标准）。
struct FormAttachmentRemoveButton: View {
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: AppSymbols.close)
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color(.tertiarySystemFill), in: .circle)
                .contentShape(Circle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 表单添加行右侧统一的 `X / Y` 数量上限标签。
struct FormAttachmentCountLabel: View {
    let current: Int
    let maximum: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text("\(current.formatted()) / \(maximum.formatted())")
            .font(.caption.monospacedDigit())
            .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
            .foregroundStyle(.secondary)
    }
}

/// 元数据/生成信息面板统一的「复制 / 已复制」轻胶囊按钮（默认中性灰底黑字，复制后切换绿色确认态）。
struct FormCopyPillButton: View {
    let isCopied: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(
                isCopied ? "已复制" : "复制",
                systemImage: isCopied ? AppSymbols.copied : AppSymbols.copy
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(isCopied ? Color.green : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(.tertiarySystemFill), in: .capsule)
            .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(.plain)
    }
}
