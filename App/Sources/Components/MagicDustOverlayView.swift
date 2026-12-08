import SwiftUI

/// 仿 Telegram 局部微光粒子整理效果的提示词覆盖层：
/// AI 魔法改写进行中时不对整个容器做整块灰蒙模糊，而是仅在局部滑动的光斑带内施加柔和局部磨砂与闪烁微尘，
/// 带外文本与卡片容器保持清晰锐利；改写完成后粒子温和消散并恢复交互。
struct MagicDustOverlayView<Content: View>: View {
    let isActive: Bool
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    @State private var isEffectMounted = false
    @State private var effectStartDate: Date?
    @State private var effectEndDate: Date?

    var body: some View {
        ZStack {
            content()
                .opacity(reduceMotion && isActive ? 0.72 : 1.0)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.15) : nil,
                    value: isActive
                )
                .allowsHitTesting(!isActive)

            if !reduceMotion, isEffectMounted {
                localizedDustLayer
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .clipped()
        .onChange(of: isActive, initial: true) { _, active in
            handleActiveChange(active)
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced {
                isEffectMounted = false
                effectStartDate = nil
                effectEndDate = nil
            } else if isActive {
                effectStartDate = Date.now
                effectEndDate = nil
                isEffectMounted = true
            }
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
            effectStartDate = nil
            effectEndDate = nil
        }
    }

    private var localizedDustLayer: some View {
        TimelineView(.animation(paused: reduceMotion || !isEffectMounted)) { context in
            let now = context.date
            let startDate = effectStartDate ?? now
            let elapsed = max(0.0, now.timeIntervalSince(startDate))
            let envelope = lifecycleEnvelope(at: now, startDate: startDate)
            let waveCenter = waveCenterPosition(elapsed: elapsed)

            ZStack {
                localizedFrostBand(waveCenter: waveCenter, intensity: envelope.intensity)
                localizedParticleCanvas(
                    elapsed: elapsed,
                    waveCenter: waveCenter,
                    intensity: envelope.intensity,
                    exitScatter: envelope.exitProgress
                )
            }
            .mask {
                edgeSofteningMask
            }
        }
    }

    /// 仅在当前滑动光斑带内生效的局部磨砂与微亮边缘，避免整块模糊或灰暗发闷。
    private func localizedFrostBand(waveCenter: Double, intensity: Double) -> some View {
        let isDark = colorScheme == .dark
        let frostOpacity = (isDark ? 0.72 : 0.64) * intensity
        let sheenOpacity = (isDark ? 0.14 : 0.24) * intensity
        let accentOpacity = (isDark ? 0.14 : 0.09) * intensity

        return ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(frostOpacity)

            LinearGradient(
                colors: [
                    Color.white.opacity(sheenOpacity),
                    Color.accentColor.opacity(accentOpacity),
                    Color.white.opacity(sheenOpacity * 0.7),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .mask {
            travelingBandMask(center: waveCenter, halfWidth: 0.20)
        }
    }

    /// 严格受限于局部光斑带内的 Telegram 风格锐利微尘粒子场，帧循环内零堆分配。
    private func localizedParticleCanvas(
        elapsed: Double,
        waveCenter: Double,
        intensity: Double,
        exitScatter: Double
    ) -> some View {
        let isDark = colorScheme == .dark
        let primaryDustColor: Color = isDark ? .white : Color(.label)
        let accentDustColor: Color = .accentColor

        return Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            guard size.width > 1, size.height > 1, intensity > 0.005 else { return }

            for grain in MagicDustConfig.particles {
                let projected = projectedAxisPosition(u: grain.u, v: grain.v)
                let delta = projected - waveCenter
                // 光斑前方收束紧凑、后方保留略长的余晖尾迹
                let sigma = delta >= 0 ? 0.115 : 0.165
                let bandWeight = exp(-(delta * delta) / (2.0 * sigma * sigma))
                guard bandWeight > 0.035 else { continue }

                let twinkleWave = 0.5 + 0.5 * sin(elapsed * grain.twinkleSpeed + grain.twinklePhase)
                let twinkle = 0.22 + 0.78 * (twinkleWave * twinkleWave)
                let alpha = bandWeight * twinkle * grain.baseOpacity * intensity
                guard alpha > 0.03 else { continue }

                let driftOffset = sin(elapsed * grain.driftSpeed + grain.twinklePhase)
                let scatterDistance = exitScatter * exitScatter * 14.0
                let x =
                    grain.u * size.width
                    + grain.driftX * driftOffset
                    + grain.scatterX * scatterDistance
                let y =
                    grain.v * size.height
                    + grain.driftY * driftOffset
                    + grain.scatterY * scatterDistance

                let scale = 0.78 + 0.35 * twinkleWave
                let radius = grain.radius * scale
                let dotRect = CGRect(
                    x: x - radius,
                    y: y - radius,
                    width: radius * 2.0,
                    height: radius * 2.0
                )

                let baseColor: Color =
                    if grain.tintRole == .accent {
                        accentDustColor
                    } else if grain.tintRole == .specular {
                        .white
                    } else {
                        primaryDustColor
                    }

                let calibratedAlpha =
                    if isDark {
                        min(0.95, alpha * 1.05)
                    } else {
                        grain.tintRole == .specular
                            ? min(0.85, alpha * 0.95)
                            : min(0.72, alpha * 0.78)
                    }

                context.fill(
                    Path(ellipseIn: dotRect),
                    with: .color(baseColor.opacity(calibratedAlpha))
                )

                // 最亮的极少数粒子叠加微弱柔光晕，提升微尘质感而不糊成大团
                if grain.hasSoftHalo, twinkleWave > 0.72, bandWeight > 0.45 {
                    let haloRadius = radius * 2.35
                    let haloRect = CGRect(
                        x: x - haloRadius,
                        y: y - haloRadius,
                        width: haloRadius * 2.0,
                        height: haloRadius * 2.0
                    )
                    context.fill(
                        Path(ellipseIn: haloRect),
                        with: .color(baseColor.opacity(calibratedAlpha * 0.20))
                    )
                }
            }
        }
    }

    private func travelingBandMask(center: Double, halfWidth: Double) -> some View {
        let leading = min(1.0, max(0.0, center - halfWidth * 1.25))
        let innerLeading = min(1.0, max(leading, center - halfWidth * 0.42))
        let peak = min(1.0, max(innerLeading, center))
        let innerTrailing = min(1.0, max(peak, center + halfWidth * 0.38))
        let trailing = min(1.0, max(innerTrailing, center + halfWidth))

        return LinearGradient(
            stops: [
                .init(color: .clear, location: leading),
                .init(color: .white.opacity(0.62), location: innerLeading),
                .init(color: .white, location: peak),
                .init(color: .white.opacity(0.58), location: innerTrailing),
                .init(color: .clear, location: trailing),
            ],
            startPoint: UnitPoint(x: 0.0, y: 0.28),
            endPoint: UnitPoint(x: 1.0, y: 0.72)
        )
    }

    /// 让局部磨砂和粒子在容器内边距处自然羽化，避免贴边硬切。
    private var edgeSofteningMask: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .white, location: 0.06),
                .init(color: .white, location: 0.94),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white, location: 0.04),
                    .init(color: .white, location: 0.96),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }

    private func handleActiveChange(_ active: Bool) {
        if active {
            guard !reduceMotion else {
                isEffectMounted = false
                return
            }
            if !isEffectMounted {
                effectStartDate = Date.now
                isEffectMounted = true
            }
            effectEndDate = nil
        } else if isEffectMounted {
            effectEndDate = Date.now
        }
    }

    private func lifecycleEnvelope(
        at now: Date,
        startDate: Date
    ) -> (intensity: Double, exitProgress: Double) {
        let elapsedSinceStart = max(0.0, now.timeIntervalSince(startDate))
        let fadeIn = Self.smoothstep(min(1.0, elapsedSinceStart / MagicDustConfig.fadeInDuration))

        guard let effectEndDate else {
            return (fadeIn, 0.0)
        }
        let elapsedSinceEnd = max(0.0, now.timeIntervalSince(effectEndDate))
        let exitProgress = min(1.0, elapsedSinceEnd / MagicDustConfig.fadeOutDuration)
        let fadeOut = 1.0 - Self.smoothstep(exitProgress)
        return (fadeIn * fadeOut, exitProgress)
    }

    private func waveCenterPosition(elapsed: Double) -> Double {
        let raw =
            elapsed.truncatingRemainder(dividingBy: MagicDustConfig.waveCycleDuration)
            / MagicDustConfig.waveCycleDuration
        // 使用平缓缓入缓出曲线让光斑像逐段整理一样自然掠过
        let eased = raw - sin(raw * .pi * 2.0) * 0.06
        return -0.20 + eased * 1.40
    }

    private func projectedAxisPosition(u: Double, v: Double) -> Double {
        // 与 travelingBandMask 的 (0, 0.28) -> (1, 0.72) 梯度轴精确对齐，保证磨砂光斑与粒子完全同步
        (u + (v - 0.28) * 0.44) / 1.1936
    }

    private static func smoothstep(_ value: Double) -> Double {
        let clamped = min(1.0, max(0.0, value))
        return clamped * clamped * (3.0 - 2.0 * clamped)
    }
}

private enum MagicDustConfig {
    static let fadeInDuration: Double = 0.28
    static let fadeOutDuration: Double = 0.42
    static let waveCycleDuration: Double = 2.15
    static let particles: [LocalizedDustGrain] = LocalizedDustGrain.makeField(count: 136)
}

private struct LocalizedDustGrain {
    enum TintRole {
        case primary
        case accent
        case specular
    }

    let u: Double
    let v: Double
    let radius: Double
    let baseOpacity: Double
    let twinkleSpeed: Double
    let twinklePhase: Double
    let driftSpeed: Double
    let driftX: Double
    let driftY: Double
    let scatterX: Double
    let scatterY: Double
    let tintRole: TintRole
    let hasSoftHalo: Bool

    static func makeField(count: Int) -> [LocalizedDustGrain] {
        var state: UInt64 = 0x5EED_CAFE_1234_5678

        func nextUnit() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let bits = (state >> 11) & ((1 << 53) - 1)
            return Double(bits) / Double(1 << 53)
        }

        var result: [LocalizedDustGrain] = []
        result.reserveCapacity(count)

        for index in 0..<count {
            // 使用 Halton/分层混合分布，避免粒子随机扎堆或留大片空洞
            let jitterU = (nextUnit() - 0.5) * 0.06
            let u = min(0.96, max(0.04, (Double(index) + 0.5) / Double(count) + jitterU))
            let rawV = nextUnit()
            // 轻微偏向文本集中的中上部区域，同时完整覆盖长文本
            let v = 0.06 + (rawV * 0.78 + nextUnit() * 0.12) * 0.96
            let clampedV = min(0.94, max(0.06, v))

            let radius = 0.85 + nextUnit() * 1.25
            let baseOpacity = 0.48 + nextUnit() * 0.47
            let twinkleSpeed = 3.8 + nextUnit() * 4.4
            let twinklePhase = nextUnit() * .pi * 2.0
            let driftSpeed = 1.1 + nextUnit() * 1.4
            let driftAngle = nextUnit() * .pi * 2.0
            let driftAmp = 1.6 + nextUnit() * 2.8
            let scatterAngle = nextUnit() * .pi * 2.0
            let scatterAmp = 0.5 + nextUnit() * 0.9

            let roleRoll = nextUnit()
            let tintRole: TintRole =
                if roleRoll < 0.34 {
                    .accent
                } else if roleRoll < 0.48 {
                    .specular
                } else {
                    .primary
                }

            result.append(
                LocalizedDustGrain(
                    u: u,
                    v: clampedV,
                    radius: radius,
                    baseOpacity: baseOpacity,
                    twinkleSpeed: twinkleSpeed,
                    twinklePhase: twinklePhase,
                    driftSpeed: driftSpeed,
                    driftX: cos(driftAngle) * driftAmp,
                    driftY: sin(driftAngle) * driftAmp,
                    scatterX: cos(scatterAngle) * scatterAmp,
                    scatterY: sin(scatterAngle) * scatterAmp,
                    tintRole: tintRole,
                    hasSoftHalo: nextUnit() > 0.82
                )
            )
        }
        return result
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
