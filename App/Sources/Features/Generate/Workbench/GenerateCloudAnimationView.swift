import CoreGraphics
import SwiftUI

/// 仿 ChatGPT 图像生成动画的画布层：
/// - 等待/潜空间阶段（无预览帧）：静谧克制的磨砂玻璃画布 + 柔和缓慢呼吸渐变 + 自上而下的微光扫描薄纱；
/// - 流式预览阶段（有中间帧）：按步数逐帧插值推进的自上而下渐进清晰揭示（上部逐帧锐化、下部保留柔焦磨砂与羽化亮边），
///   帧间交叉淡化并与成图保持 1:1 比例对齐，完成时平滑消散为清晰终图。
struct GenerateCloudAnimationView: View {
    let previewData: Data?
    var completedSteps: Int?
    var totalSteps: Int = 28
    var isCompleting: Bool = false
    var isQueued: Bool = false

    @State private var currentPreview: CGImage?
    @State private var previousPreview: CGImage?
    @State private var frameBlend: Double = 1.0
    @State private var previewAppearOpacity: Double = 0.0

    // 通过 TimelineView 逐帧做三次缓出插值，确保 LinearGradient 羽化遮罩与柔光前沿在 60/120fps 下真正连续滑落
    @State private var revealFrom: Double = 0.0
    @State private var revealTo: Double = 0.0
    @State private var revealStartDate: Date = Date.now
    @State private var revealDuration: Double = 0.55

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let scanCycleDuration: Double = 2.1
    private static let curtainFeather: Double = 0.22

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || (isQueued && currentPreview == nil))) { context in
            let now = context.date
            let elapsed = reduceMotion ? 0.0 : now.timeIntervalSinceReferenceDate
            let revealProgress = currentRevealProgress(at: now)

            ZStack {
                latentFrostedBase(elapsed: elapsed)

                if let currentPreview {
                    progressiveRevealLayer(
                        current: currentPreview,
                        previous: previousPreview,
                        revealProgress: revealProgress,
                        elapsed: elapsed
                    )
                    .opacity(previewAppearOpacity)
                }

                perimeterRim
            }
        }
        .task(id: previewData) {
            await decodeAndCrossfadePreview(previewData)
        }
        .onChange(of: targetRevealProgress, initial: true) { _, target in
            advanceReveal(to: target, duration: isCompleting ? 0.44 : 0.58)
        }
        .onChange(of: isCompleting) { _, completing in
            if completing {
                advanceReveal(to: 1.0, duration: 0.44)
            }
        }
        .accessibilityLabel("正在生成图像")
    }

    private var targetRevealProgress: Double {
        if isCompleting {
            return 1.0
        }
        guard currentPreview != nil else {
            return 0.0
        }
        if let completedSteps, totalSteps > 0 {
            if completedSteps <= 0 {
                return 0.08
            }
            let clampedFraction = min(1.0, max(0.0, Double(completedSteps) / Double(totalSteps)))
            return 0.16 + 0.78 * pow(clampedFraction, 0.9)
        }
        // 无步数遥测（如局部重绘/精修或非流式源图预览）：保持柔和的半柔焦揭示态
        return 0.24
    }

    private func currentRevealProgress(at now: Date) -> Double {
        guard !reduceMotion, revealDuration > 0 else {
            return revealTo
        }
        let elapsed = max(0.0, now.timeIntervalSince(revealStartDate))
        let normalized = min(1.0, elapsed / revealDuration)
        let inverse = 1.0 - normalized
        let easedOut = 1.0 - inverse * inverse * inverse
        return revealFrom + (revealTo - revealFrom) * easedOut
    }

    private func advanceReveal(to target: Double, duration: Double) {
        let clampedTarget = min(1.0, max(0.0, target))
        let now = Date.now
        let current = currentRevealProgress(at: now)
        revealFrom = current
        revealTo = clampedTarget
        revealStartDate = now
        revealDuration = reduceMotion ? 0.0 : duration
    }

    private func decodeAndCrossfadePreview(_ data: Data?) async {
        guard let data, !data.isEmpty else {
            currentPreview = nil
            previousPreview = nil
            frameBlend = 1.0
            previewAppearOpacity = 0.0
            revealFrom = 0.0
            revealTo = 0.0
            revealStartDate = Date.now
            return
        }
        guard let decoded = await Self.decodePreview(from: data), !Task.isCancelled else {
            return
        }
        if currentPreview == nil {
            currentPreview = decoded
            previousPreview = nil
            frameBlend = 1.0
            let appearDuration = reduceMotion ? 0.15 : (isCompleting ? 0.18 : 0.36)
            withAnimation(.easeOut(duration: appearDuration)) {
                previewAppearOpacity = 1.0
            }
            advanceReveal(to: targetRevealProgress, duration: isCompleting ? 0.44 : 0.62)
        } else {
            previousPreview = currentPreview
            currentPreview = decoded
            frameBlend = 0.0
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOut(duration: 0.26)) {
                frameBlend = 1.0
            }
        }
    }

    @concurrent
    private static func decodePreview(from data: Data) async -> CGImage? {
        DataImageView.decodeCGImage(from: data, maxPixelSize: 1_024)
    }

    // MARK: - 等待 / 潜空间磨砂画布

    private func latentFrostedBase(elapsed: Double) -> some View {
        ZStack {
            calmAtmosphericMesh(elapsed: elapsed)
            ambientBreathBloom(elapsed: elapsed)
            if currentPreview == nil && !isQueued {
                waitingTopToBottomShimmer(elapsed: elapsed)
            }
            if currentPreview == nil {
                waitingFocalSymbol(elapsed: elapsed)
            }
        }
    }

    private func waitingFocalSymbol(elapsed: Double) -> some View {
        let wave = (sin(elapsed * 2.4) + 1.0) * 0.5
        let symbolOpacity: Double =
            if isQueued {
                0.30
            } else if reduceMotion {
                0.70
            } else {
                0.45 + 0.43 * wave
            }
        let symbolScale: CGFloat =
            if isQueued || reduceMotion {
                1.0
            } else {
                0.92 + 0.16 * wave
            }

        return Image(systemName: isQueued ? AppSymbols.queued : AppSymbols.sparkles)
            .font(.system(size: 30, weight: .light))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.secondary)
            .scaleEffect(symbolScale)
            .opacity(symbolOpacity)
            .allowsHitTesting(false)
    }

    private func calmAtmosphericMesh(elapsed: Double) -> some View {
        let speedScale = isQueued ? 0.22 : 1.0
        let amp: Float = isQueued ? 0.04 : 0.11
        let driftA = reduceMotion ? Float(0.0) : Float(sin(elapsed * 0.72 * speedScale)) * amp
        let driftB = reduceMotion ? Float(0.0) : Float(cos(elapsed * 0.65 * speedScale)) * amp
        let driftC = reduceMotion ? Float(0.0) : Float(sin(elapsed * 0.86 * speedScale + 1.1)) * (amp * 0.85)

        let points: [SIMD2<Float>] = [
            SIMD2(0.0, 0.0), SIMD2(0.5 + driftA, 0.0), SIMD2(1.0, 0.0),
            SIMD2(0.0, 0.5 + driftB), SIMD2(0.5 + driftC, 0.5 - driftA), SIMD2(1.0, 0.5 - driftB),
            SIMD2(0.0, 1.0), SIMD2(0.5 - driftC, 1.0), SIMD2(1.0, 1.0),
        ]

        return MeshGradient(
            width: 3,
            height: 3,
            points: points,
            colors: latentPalette
        )
        .scaleEffect(1.06)
    }

    private func ambientBreathBloom(elapsed: Double) -> some View {
        let breath = reduceMotion ? 0.55 : (0.42 + (sin(elapsed * 1.55) + 1.0) * 0.29)
        let baseStrength: Double =
            if isQueued {
                colorScheme == .dark ? 0.04 : 0.18
            } else {
                colorScheme == .dark ? 0.14 : 0.48
            }
        let tintOpacity = baseStrength * breath
        return RadialGradient(
            colors: [
                Color.white.opacity(tintOpacity),
                .clear,
            ],
            center: UnitPoint(
                x: 0.5 + (reduceMotion || isQueued ? 0.0 : sin(elapsed * 0.75) * 0.12),
                y: 0.42 + (reduceMotion || isQueued ? 0.0 : cos(elapsed * 0.62) * 0.12)
            ),
            startRadius: 12,
            endRadius: 280
        )
        .allowsHitTesting(false)
    }

    private func waitingTopToBottomShimmer(elapsed: Double) -> some View {
        GeometryReader { proxy in
            if !reduceMotion {
                let raw = elapsed.truncatingRemainder(dividingBy: Self.scanCycleDuration) / Self.scanCycleDuration
                let eased = raw - sin(raw * .pi * 2.0) * 0.04
                let bandHeight = proxy.size.height * 0.48
                let offsetY = -bandHeight + (proxy.size.height + bandHeight) * eased
                let edgeFade = sin(raw * .pi)
                let peakAlpha = (colorScheme == .dark ? 0.22 : 0.64) * edgeFade

                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: Color.white.opacity(peakAlpha * 0.42), location: 0.30),
                        .init(color: Color.white.opacity(peakAlpha), location: 0.50),
                        .init(color: Color.white.opacity(peakAlpha * 0.35), location: 0.74),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: bandHeight)
                .offset(y: offsetY)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - 流式自上而下渐进清晰揭示层

    private func progressiveRevealLayer(
        current: CGImage,
        previous: CGImage?,
        revealProgress: Double,
        elapsed: Double
    ) -> some View {
        let frontier = -0.18 + revealProgress * 1.44
        let curtainTop = frontier - Self.curtainFeather
        let curtainVisible = curtainTop < 1.0
        let residualBlur: Double =
            if isCompleting {
                max(0.0, (1.0 - revealProgress) * 4.0)
            } else if reduceMotion {
                max(0.0, (1.0 - revealProgress) * 7.5)
            } else {
                max(0.0, (1.0 - revealProgress) * 5.2)
            }

        return ZStack {
            // 上部清晰 / 渐进锐化层：与最终 DataImageView 保持 1:1 .fit 几何一致，完成时零缩放跳变
            crossfadedPreview(current: current, previous: previous)
                .blur(radius: residualBlur, opaque: true)

            // 下部重度柔焦磨砂幕布：通过羽化渐变遮罩自上而下平滑滑落消散
            if curtainVisible {
                ZStack {
                    crossfadedPreview(current: current, previous: previous)
                        .blur(radius: 26, opaque: true)

                    Rectangle()
                        .fill(
                            Color.white.opacity(
                                colorScheme == .dark ? 0.055 : 0.16
                            )
                        )
                }
                .mask {
                    curtainMask(frontier: frontier)
                }
                .allowsHitTesting(false)
            }

            // 沿清晰/模糊交界处滑落的柔光扫描带 + 未揭示区的静谧微光
            if !reduceMotion, curtainVisible {
                frontierLuminousVeil(frontier: frontier, elapsed: elapsed)
            }
        }
    }

    private func crossfadedPreview(current: CGImage, previous: CGImage?) -> some View {
        ZStack {
            if let previous, frameBlend < 0.999 {
                Image(decorative: previous, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }

            Image(decorative: current, scale: 1.0)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .opacity(previous == nil ? 1.0 : frameBlend)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func curtainMask(frontier: Double) -> some View {
        let start = min(1.0, max(0.0, frontier - Self.curtainFeather))
        let mid = min(1.0, max(start, frontier))
        let end = min(1.0, max(mid, frontier + Self.curtainFeather))

        return LinearGradient(
            stops: [
                .init(color: .clear, location: start),
                .init(color: .white.opacity(0.46), location: mid),
                .init(color: .white, location: end),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func frontierLuminousVeil(frontier: Double, elapsed: Double) -> some View {
        GeometryReader { proxy in
            let clampedFrontier = min(1.15, max(-0.12, frontier))
            let veilFade = max(0.0, min(1.0, (1.14 - clampedFrontier) / 0.24))
            let breath = 0.78 + 0.22 * sin(elapsed * 2.6)
            let glowPeak = (colorScheme == .dark ? 0.34 : 0.42) * veilFade * breath
            let linePeak = (colorScheme == .dark ? 0.72 : 0.88) * veilFade * breath

            let glowHeight: CGFloat = 36
            let centerY = proxy.size.height * clampedFrontier

            // 清晰/柔焦交界处的中性柔光晕染带 + 细亮扫描线，确保明暗画作上推进前沿都克制可见
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color.white.opacity(glowPeak * 0.42), location: 0.32),
                    .init(color: Color.white.opacity(glowPeak * 0.85), location: 0.50),
                    .init(color: Color.white.opacity(glowPeak * 0.32), location: 0.70),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: glowHeight)
            .offset(y: centerY - glowHeight * 0.5)

            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(linePeak * 0.25),
                            Color.white.opacity(linePeak * 0.85),
                            Color.white.opacity(linePeak * 0.25),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 1.5)
                .shadow(color: Color.white.opacity(0.28 * veilFade), radius: 3, y: 0)
                .offset(y: centerY - 0.75)

            // 下方尚未揭示区域的缓慢呼吸扫光，保证步间等待时画面始终细腻有生命力
            let subCycle = elapsed.truncatingRemainder(dividingBy: 2.2) / 2.2
            let subStartY = max(0.0, centerY)
            let remainingHeight = max(0.0, proxy.size.height - subStartY)
            if remainingHeight > 24, veilFade > 0.05 {
                let sweepHeight = min(proxy.size.height * 0.38, remainingHeight * 0.9)
                let sweepOffset = subStartY - sweepHeight * 0.5 + (remainingHeight + sweepHeight * 0.5) * subCycle
                let sweepAlpha = (colorScheme == .dark ? 0.14 : 0.28) * sin(subCycle * .pi) * veilFade

                LinearGradient(
                    colors: [
                        .clear,
                        Color.white.opacity(sweepAlpha),
                        .clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: sweepHeight)
                .offset(y: sweepOffset)
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - 中性细描边与磨砂调色盘

    private var perimeterRim: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(
                Color(.separator).opacity(colorScheme == .dark ? 0.38 : 0.48),
                lineWidth: 1
            )
            .opacity(isCompleting ? 0.0 : 1.0)
            .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.3), value: isCompleting)
            .allowsHitTesting(false)
    }

    private var latentPalette: [Color] {
        if isQueued {
            if colorScheme == .dark {
                return [
                    Color(white: 0.12),
                    Color(white: 0.15),
                    Color(white: 0.12),
                    Color(white: 0.14),
                    Color(white: 0.17),
                    Color(white: 0.14),
                    Color(white: 0.11),
                    Color(white: 0.14),
                    Color(white: 0.11),
                ]
            }
            return [
                Color(white: 0.91),
                Color(white: 0.94),
                Color(white: 0.90),
                Color(white: 0.93),
                Color(white: 0.96),
                Color(white: 0.92),
                Color(white: 0.89),
                Color(white: 0.92),
                Color(white: 0.90),
            ]
        }

        if colorScheme == .dark {
            return [
                Color(white: 0.14),
                Color(white: 0.19),
                Color(white: 0.15),
                Color(white: 0.17),
                Color(white: 0.24),
                Color(white: 0.18),
                Color(white: 0.12),
                Color(white: 0.18),
                Color(white: 0.14),
            ]
        }
        return [
            Color(white: 0.88),
            Color(white: 0.93),
            Color(white: 0.89),
            Color(white: 0.92),
            Color(white: 0.98),
            Color(white: 0.91),
            Color(white: 0.87),
            Color(white: 0.92),
            Color(white: 0.88),
        ]
    }
}

#Preview {
    GenerateCloudAnimationView(previewData: nil)
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .padding(24)
}
