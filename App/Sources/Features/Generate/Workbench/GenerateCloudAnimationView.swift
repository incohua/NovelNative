import Accelerate
import CoreGraphics
import SwiftUI
import UIKit

/// 克制的生成等待与流式渐进清晰画布层：
/// - 等待/潜空间阶段（无预览帧）：静谧克制的磨砂玻璃画布 + 柔和缓慢呼吸渐变 + 中性细描边（30fps 低功耗驱动，预览就绪即停绘）；
/// - 流式预览阶段（有中间帧）：后台一次性生成预模糊缓冲，由 Core Animation `CAGradientLayer` 遮罩在 Render Server 120Hz
///   平滑自上而下揭示清晰画面，彻底消除主线程 120fps `TimelineView` 重建与双份实时高斯模糊开销。
struct GenerateCloudAnimationView: View {
    let previewData: Data?
    var precomputedFingerprint: String? = nil
    var completedSteps: Int?
    var totalSteps: Int = 28
    var isCompleting: Bool = false
    var isQueued: Bool = false

    @State private var decodedPreview: DecodedPreviewPair?
    @State private var loadedPreviewFingerprint: String?
    @State private var previewAppearOpacity: Double = 0.0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let scanCycleDuration: Double = 2.8
    private static let waitingFrameInterval: TimeInterval = 1.0 / 30.0

    private var previewFingerprint: String? {
        guard let previewData, !previewData.isEmpty else { return nil }
        return precomputedFingerprint ?? DataImageView.fingerprint(for: previewData)
    }

    private var isCoveredByPreview: Bool {
        decodedPreview != nil && previewAppearOpacity >= 0.999
    }

    var body: some View {
        ZStack {
            if !isCoveredByPreview {
                if reduceMotion || (isQueued && decodedPreview == nil) {
                    latentFrostedBase(elapsed: 0.0)
                } else {
                    TimelineView(
                        .periodic(
                            from: .now,
                            by: Self.waitingFrameInterval
                        )
                    ) { context in
                        latentFrostedBase(elapsed: context.date.timeIntervalSinceReferenceDate)
                    }
                }
            }

            if let decodedPreview {
                ProgressivePreviewCurtainView(
                    sharpImage: decodedPreview.sharp,
                    blurredImage: decodedPreview.blurred,
                    revealProgress: targetRevealProgress,
                    isCompleting: isCompleting,
                    isDark: colorScheme == .dark,
                    reduceMotion: reduceMotion
                )
                .opacity(previewAppearOpacity)
            }

            perimeterRim
        }
        .task(id: previewFingerprint) {
            await decodeAndApplyPreview(data: previewData, fingerprint: previewFingerprint)
        }
        .accessibilityLabel("正在生成图像")
    }

    private var targetRevealProgress: Double {
        if isCompleting {
            return 1.0
        }
        guard decodedPreview != nil else {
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

    private func decodeAndApplyPreview(data: Data?, fingerprint: String?) async {
        guard let data, !data.isEmpty, let fingerprint else {
            decodedPreview = nil
            loadedPreviewFingerprint = nil
            previewAppearOpacity = 0.0
            return
        }
        if loadedPreviewFingerprint == fingerprint, decodedPreview != nil {
            return
        }
        guard let decoded = await Self.decodePreviewPair(from: data), !Task.isCancelled else {
            return
        }
        let wasEmpty = decodedPreview == nil
        loadedPreviewFingerprint = fingerprint
        decodedPreview = decoded
        if wasEmpty {
            let appearDuration = reduceMotion ? 0.15 : (isCompleting ? 0.18 : 0.34)
            withAnimation(.easeOut(duration: appearDuration)) {
                previewAppearOpacity = 1.0
            }
        }
    }

    @concurrent
    private nonisolated static func decodePreviewPair(from data: Data) async -> DecodedPreviewPair? {
        guard let sharp = DataImageView.decodeCGImage(from: data, maxPixelSize: 1_024) else {
            return nil
        }
        let blurred = makePreblurredImage(from: sharp) ?? sharp
        return DecodedPreviewPair(sharp: sharp, blurred: blurred)
    }

    /// 在后台线程用 `vImageBoxConvolve_ARGB8888` 一次性生成缩小预模糊位图，替代 120fps 实时 `.blur(radius: 26)`。
    private nonisolated static func makePreblurredImage(from source: CGImage) -> CGImage? {
        let srcWidth = source.width
        let srcHeight = source.height
        guard srcWidth > 0, srcHeight > 0 else { return nil }

        let maxSide: CGFloat = 240
        let scale = min(1.0, maxSide / CGFloat(max(srcWidth, srcHeight)))
        let width = max(16, Int((CGFloat(srcWidth) * scale).rounded()))
        let height = max(16, Int((CGFloat(srcHeight) * scale).rounded()))
        let bytesPerRow = width * 4
        let byteCount = bytesPerRow * height

        var bufferA = [UInt8](repeating: 0, count: byteCount)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let drew = bufferA.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress,
                let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                )
            else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }

        var bufferB = [UInt8](repeating: 0, count: byteCount)
        let kernel: UInt32 = 17
        let flags = vImage_Flags(kvImageEdgeExtend)

        let convolved = bufferA.withUnsafeMutableBytes { ptrA -> Bool in
            bufferB.withUnsafeMutableBytes { ptrB -> Bool in
                guard let baseA = ptrA.baseAddress, let baseB = ptrB.baseAddress else { return false }
                var imgA = vImage_Buffer(
                    data: baseA,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow
                )
                var imgB = vImage_Buffer(
                    data: baseB,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: bytesPerRow
                )
                // 三次 Box Convolve 数学等价于高质量平滑高斯模糊，耗时 < 1.5ms
                guard
                    vImageBoxConvolve_ARGB8888(&imgA, &imgB, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError,
                    vImageBoxConvolve_ARGB8888(&imgB, &imgA, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError,
                    vImageBoxConvolve_ARGB8888(&imgA, &imgB, nil, 0, 0, kernel, kernel, nil, flags) == kvImageNoError
                else {
                    return false
                }
                return true
            }
        }
        guard convolved else { return nil }

        let data = Data(bufferB)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: - 等待 / 潜空间磨砂画布

    private func latentFrostedBase(elapsed: Double) -> some View {
        ZStack {
            calmAtmosphericMesh(elapsed: elapsed)
            ambientBreathBloom(elapsed: elapsed)
            if decodedPreview == nil && !isQueued {
                waitingTopToBottomShimmer(elapsed: elapsed)
            }
            if decodedPreview == nil {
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
                let peakAlpha = (colorScheme == .dark ? 0.11 : 0.34) * edgeFade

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
                    Color(white: 0.12), Color(white: 0.15), Color(white: 0.12),
                    Color(white: 0.14), Color(white: 0.17), Color(white: 0.14),
                    Color(white: 0.11), Color(white: 0.14), Color(white: 0.11),
                ]
            }
            return [
                Color(white: 0.91), Color(white: 0.94), Color(white: 0.90),
                Color(white: 0.93), Color(white: 0.96), Color(white: 0.92),
                Color(white: 0.89), Color(white: 0.92), Color(white: 0.90),
            ]
        }

        if colorScheme == .dark {
            return [
                Color(white: 0.14), Color(white: 0.19), Color(white: 0.15),
                Color(white: 0.17), Color(white: 0.24), Color(white: 0.18),
                Color(white: 0.12), Color(white: 0.18), Color(white: 0.14),
            ]
        }
        return [
            Color(white: 0.88), Color(white: 0.93), Color(white: 0.89),
            Color(white: 0.92), Color(white: 0.98), Color(white: 0.91),
            Color(white: 0.87), Color(white: 0.92), Color(white: 0.88),
        ]
    }
}

private struct DecodedPreviewPair: Sendable {
    let sharp: CGImage
    let blurred: CGImage
}

/// Core Animation Render Server 驱动的流式渐进清晰揭示层：
/// 底层承载锐利帧，上层承载后台预模糊帧，通过 `CAGradientLayer` 遮罩 `CABasicAnimation(keyPath: "locations")`
/// 实现零主线程帧循环的 120Hz 自上而下平滑滑落揭示。
private struct ProgressivePreviewCurtainView: UIViewRepresentable {
    let sharpImage: CGImage
    let blurredImage: CGImage
    let revealProgress: Double
    let isCompleting: Bool
    let isDark: Bool
    let reduceMotion: Bool

    func makeUIView(context: Context) -> ProgressivePreviewCurtainUIView {
        let view = ProgressivePreviewCurtainUIView()
        view.configure(
            sharpImage: sharpImage,
            blurredImage: blurredImage,
            revealProgress: revealProgress,
            isCompleting: isCompleting,
            isDark: isDark,
            reduceMotion: reduceMotion,
            animated: false
        )
        return view
    }

    func updateUIView(_ uiView: ProgressivePreviewCurtainUIView, context: Context) {
        uiView.configure(
            sharpImage: sharpImage,
            blurredImage: blurredImage,
            revealProgress: revealProgress,
            isCompleting: isCompleting,
            isDark: isDark,
            reduceMotion: reduceMotion,
            animated: true
        )
    }
}

private final class ProgressivePreviewCurtainUIView: UIView {
    private static let curtainFeather: Double = 0.24

    private let sharpImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        return view
    }()

    private let blurredContainerView: UIView = {
        let view = UIView()
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()

    private let blurredImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        return view
    }()

    private let frostTintView: UIView = {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }()

    private let curtainMaskLayer: CAGradientLayer = {
        let layer = CAGradientLayer()
        layer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.withAlphaComponent(0.46).cgColor,
            UIColor.white.cgColor,
        ]
        layer.startPoint = CGPoint(x: 0.5, y: 0.0)
        layer.endPoint = CGPoint(x: 0.5, y: 1.0)
        layer.locations = [0.0, 0.0, 0.06]
        return layer
    }()

    private var lastSharpIdentity: ObjectIdentifier?
    private var lastRevealProgress: Double = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        addSubview(sharpImageView)
        addSubview(blurredContainerView)
        blurredContainerView.addSubview(blurredImageView)
        blurredContainerView.addSubview(frostTintView)
        blurredContainerView.layer.mask = curtainMaskLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sharpImageView.frame = bounds
        blurredContainerView.frame = bounds
        blurredImageView.frame = bounds
        frostTintView.frame = bounds
        curtainMaskLayer.frame = blurredContainerView.bounds
        CATransaction.commit()
    }

    func configure(
        sharpImage: CGImage,
        blurredImage: CGImage,
        revealProgress: Double,
        isCompleting: Bool,
        isDark: Bool,
        reduceMotion: Bool,
        animated: Bool
    ) {
        frostTintView.backgroundColor = UIColor.white.withAlphaComponent(isDark ? 0.045 : 0.13)

        let sharpID = ObjectIdentifier(sharpImage)
        if lastSharpIdentity != sharpID {
            let hadPrevious = lastSharpIdentity != nil
            lastSharpIdentity = sharpID
            let nextSharp = UIImage(cgImage: sharpImage)
            let nextBlurred = UIImage(cgImage: blurredImage)

            if animated && hadPrevious {
                let duration = reduceMotion ? 0.12 : 0.24
                let transition = CATransition()
                transition.type = .fade
                transition.duration = duration
                sharpImageView.layer.add(transition, forKey: "previewCrossfade")
                blurredImageView.layer.add(transition, forKey: "blurredCrossfade")
            }
            sharpImageView.image = nextSharp
            blurredImageView.image = nextBlurred
        }

        let clampedProgress = min(1.0, max(0.0, revealProgress))
        guard abs(clampedProgress - lastRevealProgress) > 0.001 else { return }
        lastRevealProgress = clampedProgress

        let targetLocations = Self.maskLocations(for: clampedProgress)
        let duration: CFTimeInterval =
            if !animated || reduceMotion {
                0
            } else {
                isCompleting ? 0.42 : 0.56
            }

        if duration > 0 {
            let fromLocations =
                curtainMaskLayer.presentation()?.locations
                ?? curtainMaskLayer.locations
                ?? targetLocations
            let anim = CABasicAnimation(keyPath: "locations")
            anim.fromValue = fromLocations
            anim.toValue = targetLocations
            anim.duration = duration
            anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            curtainMaskLayer.removeAnimation(forKey: "curtainLocations")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            curtainMaskLayer.locations = targetLocations
            CATransaction.commit()
            curtainMaskLayer.add(anim, forKey: "curtainLocations")
        } else {
            curtainMaskLayer.removeAnimation(forKey: "curtainLocations")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            curtainMaskLayer.locations = targetLocations
            CATransaction.commit()
        }
    }

    private static func maskLocations(for revealProgress: Double) -> [NSNumber] {
        let frontier = -0.18 + revealProgress * 1.44
        let start = min(1.0, max(0.0, frontier - curtainFeather))
        let mid = min(1.0, max(start, frontier))
        let end = min(1.0, max(mid, frontier + curtainFeather))
        return [
            NSNumber(value: start),
            NSNumber(value: mid),
            NSNumber(value: end),
        ]
    }
}

#Preview {
    GenerateCloudAnimationView(previewData: nil)
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
        .padding(24)
}
