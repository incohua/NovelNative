import NovelCore
import SwiftUI
import UIKit

/// 紧凑队列状态指示器（对齐顶栏 `QuotaRingView` 环形仪表语言：极简进度环 + 等宽张数，零多余说明）。
/// - `.toolbar`：嵌入生成页顶栏右上原生 Liquid Glass 容器（不叠加自定义 `.glassEffect`，杜绝双层玻璃与遮挡主画布）；
/// - `.embedded`：嵌入提示词展开编辑卡片操作栏，采用卡片内嵌中性底 `Color(.tertiarySystemFill)`。
/// 仅订阅 `GenerationQueueModel`，避免 SSE 中间帧或排队变动波及外层视图重绘；
/// 不确定态旋转下沉 Render Server `.repeatForever()`，主线程零 120fps 轮询。
struct GenerateQueueStatusIndicatorView: View {
    enum Style {
        case toolbar
        case embedded
    }

    let queue: GenerationQueueModel
    var style: Style = .toolbar
    var onTap: () -> Void
    var onStopCurrent: () -> Void
    var onStopAll: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var totalCount: Int {
        max(1, queue.totalSessionImageCount)
    }

    private var currentOrdinal: Int {
        max(1, queue.currentImageOrdinal)
    }

    private var showsMultiCountCapsule: Bool {
        totalCount > 1
    }

    private var morphAnimation: Animation {
        AppMotion.snappy(reduceMotion: reduceMotion)
    }

    var body: some View {
        Group {
            switch style {
            case .toolbar:
                Button(action: onTap) {
                    toolbarContent
                        .animation(morphAnimation, value: showsMultiCountCapsule)
                }
                .accessibilityLabel(accessibilityLabelText)
                .accessibilityHint("轻点管理生成队列，长按可停止生成")
            case .embedded:
                Button(action: onTap) {
                    embeddedContent
                        .animation(morphAnimation, value: showsMultiCountCapsule)
                }
                .buttonStyle(AppPressButtonStyle.pill)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabelText)
                .accessibilityHint("轻点管理生成队列，长按可停止生成")
            }
        }
        .contextMenu {
            Button("查看队列", systemImage: AppSymbols.queueList, action: onTap)

            if !queue.queuedJobs.isEmpty {
                Button("停止当前", systemImage: AppSymbols.stopSquare, action: onStopCurrent)
            }

            Button("全部停止", systemImage: AppSymbols.stopSquare, role: .destructive, action: onStopAll)
        }
        .accessibilityIdentifier(AccessibilityID.Generate.queueStatusButton)
    }

    @ViewBuilder
    private var toolbarContent: some View {
        if showsMultiCountCapsule {
            HStack(spacing: 5) {
                QueueProgressRingView(
                    progress: queue.indicatorProgress,
                    diameter: 18,
                    lineWidth: 2.2,
                    reduceMotion: reduceMotion
                )

                Text("\(currentOrdinal)/\(totalCount)")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(morphAnimation, value: currentOrdinal)
                    .animation(morphAnimation, value: totalCount)
            }
        } else {
            ZStack {
                QueueProgressRingView(
                    progress: queue.indicatorProgress,
                    diameter: 24,
                    lineWidth: 2.4,
                    reduceMotion: reduceMotion
                )

                Text("\(currentOrdinal)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.primary)
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(morphAnimation, value: currentOrdinal)
            }
            .frame(width: 26, height: 26)
        }
    }

    @ViewBuilder
    private var embeddedContent: some View {
        if showsMultiCountCapsule {
            HStack(spacing: 5) {
                QueueProgressRingView(
                    progress: queue.indicatorProgress,
                    diameter: 18,
                    lineWidth: 2.2,
                    reduceMotion: reduceMotion
                )

                Text("\(currentOrdinal)/\(totalCount)")
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(morphAnimation, value: currentOrdinal)
                    .animation(morphAnimation, value: totalCount)
            }
            .padding(.leading, 9)
            .padding(.trailing, 11)
            .frame(height: 36)
            .background(Color(.tertiarySystemFill), in: .capsule)
            .contentShape(.capsule.inset(by: -4))
        } else {
            ZStack {
                QueueProgressRingView(
                    progress: queue.indicatorProgress,
                    diameter: 22,
                    lineWidth: 2.2,
                    reduceMotion: reduceMotion
                )

                Text("\(currentOrdinal)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.primary)
                    .contentTransition(AppMotion.numericTransition(reduceMotion: reduceMotion))
                    .animation(morphAnimation, value: currentOrdinal)
            }
            .frame(width: 36, height: 36)
            .background(Color(.tertiarySystemFill), in: .circle)
            .contentShape(Circle().inset(by: -4))
        }
    }

    private var accessibilityLabelText: String {
        if showsMultiCountCapsule {
            return String(localized: "生成中，第 \(currentOrdinal.formatted()) 张，共 \(totalCount.formatted()) 张")
        }
        return String(localized: "生成中，剩余 1 张")
    }
}

/// 队列进度环：保持单一稳定视图层级，底层轨道常驻；
/// 不确定态由 Core Animation Render Server 驱动（不被父级弹性事务打断重置），有步数时平滑交叉淡入确定态进度弧。
private struct QueueProgressRingView: View {
    let progress: Double?
    let diameter: CGFloat
    let lineWidth: CGFloat
    let reduceMotion: Bool

    private var determinateFraction: Double? {
        guard let progress, progress > 0 else { return nil }
        return min(1.0, max(0.06, progress))
    }

    private var isDeterminate: Bool {
        determinateFraction != nil
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(.tertiarySystemFill), lineWidth: lineWidth)

            IndeterminateSpinRingView(
                lineWidth: lineWidth,
                isSpinning: !isDeterminate && !reduceMotion,
                isReduceMotion: reduceMotion
            )
            .opacity(isDeterminate ? 0 : 1)
            .animation(.easeOut(duration: 0.16), value: isDeterminate)

            Circle()
                .trim(from: 0.0, to: determinateFraction ?? 0.06)
                .stroke(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .opacity(isDeterminate ? 1 : 0)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.24), value: determinateFraction
                )
                .animation(.easeOut(duration: 0.16), value: isDeterminate)
        }
        .padding(lineWidth / 2)
        .frame(width: diameter, height: diameter)
    }
}

/// Core Animation Render-Server 不确定态旋转弧（独立于 SwiftUI 隐式事务，连点排队或尺寸微调零抽搐）。
private struct IndeterminateSpinRingView: UIViewRepresentable {
    let lineWidth: CGFloat
    let isSpinning: Bool
    let isReduceMotion: Bool

    func makeUIView(context: Context) -> IndeterminateSpinRingUIView {
        let view = IndeterminateSpinRingUIView()
        view.update(lineWidth: lineWidth, isSpinning: isSpinning, isReduceMotion: isReduceMotion)
        return view
    }

    func updateUIView(_ uiView: IndeterminateSpinRingUIView, context: Context) {
        uiView.update(lineWidth: lineWidth, isSpinning: isSpinning, isReduceMotion: isReduceMotion)
    }
}

private final class IndeterminateSpinRingUIView: UIView {
    private static let rotationAnimationKey = "queue.indeterminate.rotation"

    private let rotatingContainer = CALayer()
    private let arcLayer = CAShapeLayer()
    private var currentLineWidth: CGFloat = 2.2
    private var shouldSpin = false
    private var isReduceMotion = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false

        arcLayer.fillColor = UIColor.clear.cgColor
        arcLayer.lineCap = .round
        arcLayer.strokeStart = 0.0
        arcLayer.strokeEnd = 0.34
        rotatingContainer.addSublayer(arcLayer)
        layer.addSublayer(rotatingContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            syncAnimation()
        }
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateStrokeColor()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 旋转动画生效期间改 bounds + position 而不改 frame，避免 transform 叠加导致锚点飘移
        rotatingContainer.bounds = bounds
        rotatingContainer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        arcLayer.frame = rotatingContainer.bounds
        let radius = max(0, min(bounds.width, bounds.height) / 2)
        arcLayer.path =
            UIBezierPath(
                arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
                radius: radius,
                startAngle: -.pi / 2,
                endAngle: 1.5 * .pi,
                clockwise: true
            ).cgPath
        CATransaction.commit()
    }

    func update(lineWidth: CGFloat, isSpinning: Bool, isReduceMotion: Bool) {
        if currentLineWidth != lineWidth {
            currentLineWidth = lineWidth
            arcLayer.lineWidth = lineWidth
        }
        self.shouldSpin = isSpinning
        self.isReduceMotion = isReduceMotion
        updateStrokeColor()
        syncAnimation()
    }

    private func updateStrokeColor() {
        let baseColor = tintColor ?? UIColor.systemBlue
        arcLayer.strokeColor = (isReduceMotion ? baseColor.withAlphaComponent(0.75) : baseColor).cgColor
    }

    private func syncAnimation() {
        guard shouldSpin, window != nil else {
            if rotatingContainer.animation(forKey: Self.rotationAnimationKey) != nil {
                rotatingContainer.removeAnimation(forKey: Self.rotationAnimationKey)
            }
            return
        }
        guard rotatingContainer.animation(forKey: Self.rotationAnimationKey) == nil else {
            return
        }
        let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = 0.0
        rotation.toValue = Double.pi * 2.0
        rotation.duration = 1.05
        rotation.repeatCount = .infinity
        rotation.isRemovedOnCompletion = false
        rotatingContainer.add(rotation, forKey: Self.rotationAnimationKey)
    }
}

#if DEBUG
    #Preview {
        let queue = GenerationQueueModel()
        let previewParams = ImageGenerationParams(model: .v45Full, prompt: "1girl, silver hair")
        let _ = queue.enqueue(
            GenerationQueueJob(
                promptPreview: "1girl, silver hair",
                expectedImageCount: 1,
                payload: .standard(
                    params: previewParams,
                    seedMode: .random,
                    startAtBaseSeed: false,
                    stylePresetID: nil,
                    stylePresetName: nil,
                    stylePresetPrompt: nil,
                    recipeVibeAttachments: [],
                    referenceSnapshot: .empty,
                    focusedInpaintContext: nil,
                    useStreaming: false
                )
            )
        )
        let _ = queue.enqueue(
            GenerationQueueJob(
                promptPreview: "1girl, sunset",
                expectedImageCount: 2,
                payload: .standard(
                    params: previewParams,
                    seedMode: .random,
                    startAtBaseSeed: false,
                    stylePresetID: UUID(),
                    stylePresetName: "水彩",
                    stylePresetPrompt: "watercolor",
                    recipeVibeAttachments: [],
                    referenceSnapshot: .empty,
                    focusedInpaintContext: nil,
                    useStreaming: false
                )
            )
        )
        GenerateQueueStatusIndicatorView(
            queue: queue,
            onTap: {},
            onStopCurrent: {},
            onStopAll: {}
        )
        .padding(24)
        .background(Color(.systemGroupedBackground))
    }
#endif
