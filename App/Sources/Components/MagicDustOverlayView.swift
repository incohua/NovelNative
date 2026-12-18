import SwiftUI
import UIKit

/// AI 魔法改写覆盖层：
/// - 改写进行中：由 Core Animation `CAEmitterLayer` + `CAGradientLayer` 在 Render Server 驱动局部滑动磨砂光带与锐利微尘粒子，
///   主线程零 120fps `TimelineView` 与零离屏多层叠加重绘；
/// - 改写完成时（`revealTrigger` 递增）：从当前柔焦平滑单调聚焦清晰，消除双段模糊回抽抖动。
struct MagicDustOverlayView<Content: View>: View {
    let isActive: Bool
    var revealTrigger: Int = 0
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var isEffectMounted = false
    @State private var contentBlurRadius: CGFloat = 0
    @State private var contentOpacity: Double = 1.0
    @State private var contentScale: CGFloat = 1.0
    @State private var settleTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            content()
                .blur(radius: reduceMotion ? 0 : contentBlurRadius)
                .scaleEffect(reduceMotion ? 1.0 : contentScale)
                .opacity(contentOpacity)
                .allowsHitTesting(!isActive)

            if !reduceMotion, isEffectMounted {
                MagicDustEmitterRepresentable(
                    isEmitting: isActive,
                    isDark: colorScheme == .dark
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .clipped()
        .onChange(of: isActive, initial: true) { _, active in
            handleActiveChange(active)
        }
        .onChange(of: revealTrigger) { oldValue, newValue in
            guard newValue > oldValue else { return }
            triggerSmoothSettleReveal()
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                settleTask?.cancel()
                settleTask = nil
                isEffectMounted = false
                contentBlurRadius = 0
                contentScale = 1.0
                contentOpacity = isActive ? 0.68 : 1.0
            } else if isActive {
                isEffectMounted = true
                contentBlurRadius = 2.4
                contentScale = 0.996
                contentOpacity = 0.72
            }
        }
        .onDisappear {
            settleTask?.cancel()
            settleTask = nil
        }
        .task(id: isActive) {
            guard !isActive, isEffectMounted else { return }
            do {
                try await Task.sleep(for: .milliseconds(460))
            } catch {
                return
            }
            guard !Task.isCancelled, !isActive else { return }
            isEffectMounted = false
        }
    }

    private func handleActiveChange(_ active: Bool) {
        settleTask?.cancel()
        settleTask = nil

        if active {
            if !reduceMotion {
                isEffectMounted = true
            }
            withAnimation(reduceMotion ? AppMotion.reduceMotionFade : .easeInOut(duration: 0.24)) {
                contentBlurRadius = reduceMotion ? 0 : 2.4
                contentScale = reduceMotion ? 1.0 : 0.996
                contentOpacity = reduceMotion ? 0.68 : 0.72
            }
        } else {
            // 单调从当前柔焦过渡到清晰终态，绝不反向拉高模糊度制造二段跳动
            withAnimation(reduceMotion ? AppMotion.reduceMotionFade : .smooth(duration: 0.42)) {
                contentBlurRadius = 0
                contentScale = 1.0
                contentOpacity = 1.0
            }
        }
    }

    private func triggerSmoothSettleReveal() {
        settleTask?.cancel()
        if reduceMotion {
            if contentOpacity >= 0.99 {
                contentOpacity = 0.72
            }
            settleTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(AppMotion.reduceMotionFade) {
                    contentOpacity = 1.0
                }
            }
            return
        }

        // 若已在柔焦态（>= 2.0）则直接顺着当前帧聚焦到清晰，不先跳升到 6.5；仅在外部直接触发揭示时给轻柔起点
        if contentBlurRadius < 1.8 {
            contentBlurRadius = 3.2
            contentOpacity = 0.76
            contentScale = 0.994
        }
        settleTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.42)) {
                contentBlurRadius = 0
                contentOpacity = 1.0
                contentScale = 1.0
            }
        }
    }
}

/// 纯 Core Animation 硬件驱动的斜向微光磨砂带 + 微尘粒子场（Render Server 独立运行，主线程 0 帧回调）。
private struct MagicDustEmitterRepresentable: UIViewRepresentable {
    let isEmitting: Bool
    let isDark: Bool

    func makeUIView(context: Context) -> MagicDustEffectUIView {
        let view = MagicDustEffectUIView()
        view.update(isEmitting: isEmitting, isDark: isDark, animated: false)
        return view
    }

    func updateUIView(_ uiView: MagicDustEffectUIView, context: Context) {
        uiView.update(isEmitting: isEmitting, isDark: isDark, animated: true)
    }
}

private final class MagicDustEffectUIView: UIView {
    private static let sparkSprite: CGImage? = makeSparkSprite()

    private let contentContainer = UIView()
    private let blurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let sheenLayer = CAGradientLayer()
    private let bandMaskLayer = CAGradientLayer()
    private let emitterLayer = CAEmitterLayer()
    private let edgeFadeMaskLayer = CAGradientLayer()

    private var currentIsEmitting = false
    private var currentIsDark = false
    private var hasConfiguredEmitter = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true

        contentContainer.isUserInteractionEnabled = false
        contentContainer.backgroundColor = .clear
        contentContainer.alpha = 0
        addSubview(contentContainer)

        blurView.isUserInteractionEnabled = false
        contentContainer.addSubview(blurView)

        sheenLayer.startPoint = CGPoint(x: 0.0, y: 0.0)
        sheenLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        blurView.layer.addSublayer(sheenLayer)

        bandMaskLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.55).cgColor,
            UIColor.white.cgColor,
            UIColor.white.withAlphaComponent(0.50).cgColor,
            UIColor.clear.cgColor,
        ]
        bandMaskLayer.startPoint = CGPoint(x: 0.0, y: 0.28)
        bandMaskLayer.endPoint = CGPoint(x: 1.0, y: 0.72)
        bandMaskLayer.locations = [0.0, 0.14, 0.22, 0.30, 0.42]
        blurView.layer.mask = bandMaskLayer

        emitterLayer.emitterShape = .rectangle
        emitterLayer.emitterMode = .surface
        emitterLayer.renderMode = .unordered
        contentContainer.layer.addSublayer(emitterLayer)

        edgeFadeMaskLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.cgColor,
            UIColor.white.cgColor,
            UIColor.clear.cgColor,
        ]
        edgeFadeMaskLayer.locations = [0.0, 0.07, 0.93, 1.0]
        edgeFadeMaskLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        edgeFadeMaskLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        contentContainer.layer.mask = edgeFadeMaskLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentContainer.frame = bounds
        blurView.frame = contentContainer.bounds
        sheenLayer.frame = blurView.bounds
        bandMaskLayer.frame = blurView.bounds
        edgeFadeMaskLayer.frame = contentContainer.bounds
        emitterLayer.frame = contentContainer.bounds
        emitterLayer.emitterPosition = CGPoint(x: bounds.midX, y: bounds.midY)
        emitterLayer.emitterSize = CGSize(
            width: max(1, bounds.width * 0.92),
            height: max(1, bounds.height * 0.88)
        )
        CATransaction.commit()
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        applyColors(isDark: currentIsDark)
        rebuildEmitterCells(isDark: currentIsDark)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, currentIsEmitting {
            startBandSweepAnimation()
        }
    }

    func update(isEmitting: Bool, isDark: Bool, animated: Bool) {
        let appearanceChanged = !hasConfiguredEmitter || currentIsDark != isDark
        let stateChanged = !hasConfiguredEmitter || currentIsEmitting != isEmitting
        currentIsDark = isDark
        currentIsEmitting = isEmitting

        if appearanceChanged {
            applyColors(isDark: isDark)
            rebuildEmitterCells(isDark: isDark)
            hasConfiguredEmitter = true
        }

        guard stateChanged else { return }

        if isEmitting {
            startBandSweepAnimation()
            emitterLayer.birthRate = 1.0
            let duration = animated ? 0.28 : 0.0
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.contentContainer.alpha = 1.0
            }
        } else {
            emitterLayer.birthRate = 0.0
            let duration = animated ? 0.40 : 0.0
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                self.contentContainer.alpha = 0.0
            } completion: { [weak self] _ in
                guard let self, !self.currentIsEmitting else { return }
                self.bandMaskLayer.removeAnimation(forKey: "bandSweep")
            }
        }
    }

    private func applyColors(isDark: Bool) {
        let sheenAlpha: CGFloat = isDark ? 0.14 : 0.24
        let accentAlpha: CGFloat = isDark ? 0.16 : 0.10
        let accent = (tintColor ?? .systemBlue).withAlphaComponent(accentAlpha).cgColor
        sheenLayer.colors = [
            UIColor.white.withAlphaComponent(sheenAlpha).cgColor,
            accent,
            UIColor.white.withAlphaComponent(sheenAlpha * 0.7).cgColor,
        ]
        blurView.alpha = isDark ? 0.68 : 0.60
    }

    private func rebuildEmitterCells(isDark: Bool) {
        guard let sprite = Self.sparkSprite else { return }
        let primaryColor: UIColor = isDark ? .white : .label
        let accentColor: UIColor = tintColor ?? .systemBlue

        let primaryCell = makeCell(
            sprite: sprite,
            color: primaryColor.withAlphaComponent(isDark ? 0.85 : 0.62),
            birthRate: 26,
            scale: 0.14,
            scaleRange: 0.08
        )
        let accentCell = makeCell(
            sprite: sprite,
            color: accentColor.withAlphaComponent(isDark ? 0.88 : 0.66),
            birthRate: 16,
            scale: 0.16,
            scaleRange: 0.08
        )
        let specularCell = makeCell(
            sprite: sprite,
            color: UIColor.white.withAlphaComponent(isDark ? 0.92 : 0.78),
            birthRate: 8,
            scale: 0.19,
            scaleRange: 0.06
        )

        emitterLayer.emitterCells = [primaryCell, accentCell, specularCell]
    }

    private func makeCell(
        sprite: CGImage,
        color: UIColor,
        birthRate: Float,
        scale: CGFloat,
        scaleRange: CGFloat
    ) -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = sprite
        cell.color = color.cgColor
        cell.birthRate = birthRate
        cell.lifetime = 1.45
        cell.lifetimeRange = 0.55
        cell.velocity = 8
        cell.velocityRange = 6
        cell.emissionRange = .pi * 2
        cell.scale = scale
        cell.scaleRange = scaleRange
        cell.scaleSpeed = -0.04
        cell.alphaRange = 0.35
        cell.alphaSpeed = -0.58
        return cell
    }

    private func startBandSweepAnimation() {
        guard bandMaskLayer.animation(forKey: "bandSweep") == nil else { return }
        let anim = CABasicAnimation(keyPath: "locations")
        anim.fromValue = [-0.45, -0.28, -0.20, -0.12, 0.05]
        anim.toValue = [0.95, 1.12, 1.20, 1.28, 1.45]
        anim.duration = 2.15
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bandMaskLayer.add(anim, forKey: "bandSweep")
    }

    private static func makeSparkSprite() -> CGImage? {
        let side = 24
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard
            let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        else {
            return nil
        }

        let center = CGPoint(x: CGFloat(side) * 0.5, y: CGFloat(side) * 0.5)
        let colors =
            [
                UIColor.white.cgColor,
                UIColor.white.withAlphaComponent(0.75).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor,
            ] as CFArray
        let locations: [CGFloat] = [0.0, 0.42, 1.0]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
            context.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: CGFloat(side) * 0.5,
                options: [.drawsBeforeStartLocation]
            )
        }
        return context.makeImage()
    }
}

#Preview {
    @Previewable @State var active = true
    VStack(spacing: 20) {
        MagicDustOverlayView(isActive: active) {
            Text(
                "1girl, silver hair, serafuku, rain-soaked neon street, cinematic lighting, painterly, intricate details, atmospheric glow"
            )
            .font(.body)
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading)
        }
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))

        Button(active ? "完成整理" : "开始 AI 整理") {
            active.toggle()
        }
        .buttonStyle(.borderedProminent)
    }
    .padding()
}
