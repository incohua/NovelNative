import SwiftUI

/// 通用底部悬浮液态玻璃撤销条（遵循 Apple HIG `liquid-glass.md` 与 `undo-and-redo.md`）：
/// 清晰告知刚删除的对象并提供 ≥ 44pt 触控热区的「撤销」与「关闭」动作；支持 1:1 跟手下滑收起与弹性回位。
struct UndoToastBanner: View {
    let message: String
    var undoAccessibilityIdentifier: String? = nil
    let onUndo: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var undoFeedbackCount = 0
    @State private var dragOffsetY: CGFloat = 0

    private var dragOpacity: Double {
        guard !reduceMotion, dragOffsetY > 0 else { return 1.0 }
        return max(0.35, 1.0 - Double(dragOffsetY / 110.0))
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                undoFeedbackCount += 1
                onUndo()
            } label: {
                Label("撤销", systemImage: AppSymbols.undo)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(Color.accentColor.opacity(0.14), in: .capsule)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(undoAccessibilityIdentifier ?? "")

            Button("关闭撤销提示", systemImage: AppSymbols.close) {
                onDismiss()
            }
            .labelStyle(.iconOnly)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color(.secondaryLabel))
            .frame(width: 44, height: 44)
            .contentShape(.circle)
            .buttonStyle(.plain)
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(minHeight: 50)
        // 整条横幅并非单一交互控件，仅保留静谧玻璃容器；避免空白区误触 .interactive() 按压缩放
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .offset(y: reduceMotion ? 0 : dragOffsetY)
        .opacity(dragOpacity)
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { value in
                    let dy = value.translation.height
                    if dy >= 0 {
                        dragOffsetY = dy
                    } else {
                        // 向上拖拽施加阻尼，传递「只能向下收起」的物理边界感
                        dragOffsetY = dy * 0.18
                    }
                }
                .onEnded { value in
                    let shouldDismiss =
                        value.translation.height > 28
                        || value.predictedEndTranslation.height > 64
                    if shouldDismiss {
                        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion, duration: 0.2)) {
                            dragOffsetY = reduceMotion ? 0 : 72
                        }
                        onDismiss()
                    } else {
                        withAnimation(AppMotion.snappy(reduceMotion: reduceMotion)) {
                            dragOffsetY = 0
                        }
                    }
                }
        )
        .sensoryFeedback(.selection, trigger: undoFeedbackCount)
        .transition(
            reduceMotion
                ? .opacity
                : .opacity.combined(with: .move(edge: .bottom))
        )
    }
}

#if DEBUG
    #Preview {
        VStack {
            Spacer()
            UndoToastBanner(
                message: "已删除「赛博夜景」",
                onUndo: {},
                onDismiss: {}
            )
            .padding(.bottom, 24)
        }
    }
#endif
