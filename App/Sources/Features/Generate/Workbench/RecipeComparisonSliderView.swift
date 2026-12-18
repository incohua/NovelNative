import NovelCore
import Nuke
import SwiftUI
import UIKit

/// 双配方滑杆对比 UIKit 引擎：
/// 左右两图直接由原生 `UIImageView` + `CALayer` 裁剪遮罩承载，拖动滑杆在 UIKit 层 120Hz 更新裁剪线与手柄，
/// 彻底消除每帧 SwiftUI 重算两张 `DataImageView`；双击使用 `UIViewPropertyAnimator` 弹性归中，支持完整 VoiceOver 调节。
struct RecipeComparisonSliderView: View {
    let sideAData: Data
    let sideBData: Data
    let sideALabel: String
    let sideBLabel: String
    let sideAPresetName: String
    let sideBPresetName: String
    @Binding var splitRatio: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            RecipeComparisonSliderRepresentable(
                sideAData: sideAData,
                sideBData: sideBData,
                splitRatio: $splitRatio,
                reduceMotion: reduceMotion
            )

            HStack {
                slotBadge(sideALabel)
                Spacer(minLength: 8)
                slotBadge(sideBLabel)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .allowsHitTesting(false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("滑杆对比，左侧 \(sideAPresetName)，右侧 \(sideBPresetName)")
        .accessibilityValue("\(Int((splitRatio * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                splitRatio = min(0.95, splitRatio + 0.1)
            case .decrement:
                splitRatio = max(0.05, splitRatio - 0.1)
            @unknown default:
                break
            }
        }
    }

    private func slotBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.55), in: .capsule)
            .allowsHitTesting(false)
    }
}

private struct RecipeComparisonSliderRepresentable: UIViewRepresentable {
    let sideAData: Data
    let sideBData: Data
    @Binding var splitRatio: CGFloat
    let reduceMotion: Bool

    func makeUIView(context: Context) -> RecipeComparisonSliderUIView {
        let view = RecipeComparisonSliderUIView()
        view.onCommitRatio = { next in
            if abs(splitRatio - next) > 0.0005 {
                splitRatio = next
            }
        }
        view.updateImages(sideAData: sideAData, sideBData: sideBData)
        view.updateSplitRatio(splitRatio, animated: false, reduceMotion: reduceMotion)
        return view
    }

    func updateUIView(_ uiView: RecipeComparisonSliderUIView, context: Context) {
        uiView.reduceMotion = reduceMotion
        uiView.onCommitRatio = { next in
            if abs(splitRatio - next) > 0.0005 {
                splitRatio = next
            }
        }
        uiView.updateImages(sideAData: sideAData, sideBData: sideBData)
        if !uiView.isInteracting {
            uiView.updateSplitRatio(splitRatio, animated: false, reduceMotion: reduceMotion)
        }
    }
}

private final class RecipeComparisonSliderUIView: UIView {
    var onCommitRatio: ((CGFloat) -> Void)?
    var reduceMotion = false
    private(set) var isInteracting = false

    private let sideBImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()

    private let sideAImageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        return view
    }()

    private let sideAClipMaskLayer: CALayer = {
        let layer = CALayer()
        layer.backgroundColor = UIColor.white.cgColor
        return layer
    }()

    private let dividerLineView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.white.withAlphaComponent(0.92)
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.35
        view.layer.shadowRadius = 2
        view.layer.shadowOffset = .zero
        view.isUserInteractionEnabled = false
        return view
    }()

    private let handleContainerView: UIVisualEffectView = {
        let effect: UIVisualEffect = UIGlassEffect(style: .regular)
        let view = UIVisualEffectView(effect: effect)
        view.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        view.layer.cornerRadius = 17
        view.clipsToBounds = false
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.22
        view.layer.shadowRadius = 6
        view.layer.shadowOffset = CGSize(width: 0, height: 2)
        view.layer.shadowPath = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 34, height: 34)).cgPath
        view.isUserInteractionEnabled = false
        return view
    }()

    private let handleIconView: UIImageView = {
        let config = UIImage.SymbolConfiguration(textStyle: .caption1).applying(
            UIImage.SymbolConfiguration(weight: .bold)
        )
        let view = UIImageView(image: UIImage(systemName: AppSymbols.swapDimensions, withConfiguration: config))
        view.tintColor = .label
        view.contentMode = .scaleAspectFit
        view.isUserInteractionEnabled = false
        return view
    }()

    private var currentRatio: CGFloat = 0.5
    private var activeResetAnimator: UIViewPropertyAnimator?

    private var loadedAFingerprint: String?
    private var loadedBFingerprint: String?
    private var taskA: ImageTask?
    private var loadTaskA: Task<Void, Never>?
    private var taskB: ImageTask?
    private var loadTaskB: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        addSubview(sideBImageView)
        addSubview(sideAImageView)
        sideAImageView.layer.mask = sideAClipMaskLayer
        addSubview(dividerLineView)
        addSubview(handleContainerView)
        handleContainerView.contentView.addSubview(handleIconView)

        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.maximumNumberOfTouches = 1
        addGestureRecognizer(panGesture)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        taskA?.cancel()
        loadTaskA?.cancel()
        taskB?.cancel()
        loadTaskB?.cancel()
        activeResetAnimator?.stopAnimation(true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        sideBImageView.frame = bounds
        sideAImageView.frame = bounds
        handleIconView.frame = handleContainerView.contentView.bounds.insetBy(dx: 8, dy: 8)
        applyDividerLayout(for: currentRatio, disableImplicitLayerActions: true)
    }

    func updateImages(sideAData: Data, sideBData: Data) {
        loadImage(
            data: sideAData,
            isSideA: true,
            into: sideAImageView,
            fingerprintSlot: &loadedAFingerprint,
            imageTaskSlot: &taskA,
            loadTaskSlot: &loadTaskA
        )
        loadImage(
            data: sideBData,
            isSideA: false,
            into: sideBImageView,
            fingerprintSlot: &loadedBFingerprint,
            imageTaskSlot: &taskB,
            loadTaskSlot: &loadTaskB
        )
    }

    func updateSplitRatio(_ ratio: CGFloat, animated: Bool, reduceMotion: Bool) {
        let clamped = min(0.95, max(0.05, ratio))
        guard abs(clamped - currentRatio) > 0.0005 else { return }
        activeResetAnimator?.stopAnimation(true)
        activeResetAnimator = nil

        if !animated || reduceMotion || bounds.width <= 0 {
            currentRatio = clamped
            applyDividerLayout(for: clamped, disableImplicitLayerActions: true)
            return
        }

        let startRatio = currentRatio
        currentRatio = clamped
        let duration: TimeInterval = 0.28
        let animator = UIViewPropertyAnimator(duration: duration, dampingRatio: 0.92)
        animator.addAnimations {
            self.applyDividerLayout(for: clamped, disableImplicitLayerActions: false)
        }
        // CALayer mask 需要显式同步 CABasicAnimation 以匹配 UIViewPropertyAnimator 曲线
        let startBounds = CGRect(x: 0, y: 0, width: bounds.width * startRatio, height: bounds.height)
        let targetBounds = CGRect(x: 0, y: 0, width: bounds.width * clamped, height: bounds.height)
        let maskAnim = CABasicAnimation(keyPath: "bounds")
        maskAnim.fromValue = NSValue(cgRect: startBounds)
        maskAnim.toValue = NSValue(cgRect: targetBounds)
        maskAnim.duration = duration
        maskAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sideAClipMaskLayer.anchorPoint = .zero
        sideAClipMaskLayer.position = .zero
        sideAClipMaskLayer.bounds = targetBounds
        CATransaction.commit()
        sideAClipMaskLayer.add(maskAnim, forKey: "splitMaskReset")

        activeResetAnimator = animator
        animator.startAnimation()
    }

    private func applyDividerLayout(for ratio: CGFloat, disableImplicitLayerActions: Bool) {
        let width = max(1, bounds.width)
        let dividerX = width * ratio
        if disableImplicitLayerActions {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sideAClipMaskLayer.anchorPoint = .zero
            sideAClipMaskLayer.position = .zero
            sideAClipMaskLayer.bounds = CGRect(x: 0, y: 0, width: dividerX, height: bounds.height)
            CATransaction.commit()
        }
        dividerLineView.frame = CGRect(x: dividerX - 0.75, y: 0, width: 1.5, height: bounds.height)
        handleContainerView.center = CGPoint(x: dividerX, y: bounds.midY)
    }

    private func loadImage(
        data: Data,
        isSideA: Bool,
        into imageView: UIImageView,
        fingerprintSlot: inout String?,
        imageTaskSlot: inout ImageTask?,
        loadTaskSlot: inout Task<Void, Never>?
    ) {
        guard !data.isEmpty else {
            imageTaskSlot?.cancel()
            imageTaskSlot = nil
            loadTaskSlot?.cancel()
            loadTaskSlot = nil
            fingerprintSlot = nil
            imageView.image = nil
            return
        }
        let fingerprint = DataImageView.fingerprint(for: data)
        guard fingerprint != fingerprintSlot else { return }
        fingerprintSlot = fingerprint
        imageTaskSlot?.cancel()
        imageTaskSlot = nil
        loadTaskSlot?.cancel()
        loadTaskSlot = nil

        let request = DataImageView.makeRequest(
            data: data,
            maxPixelSize: GalleryImagePipeline.defaultFullImageMaxPixelSize
        )
        if let cached = GalleryImagePipeline.shared.cache[request] {
            imageView.image = cached.image
            return
        }

        let task = GalleryImagePipeline.shared.imageTask(with: request)
        imageTaskSlot = task
        loadTaskSlot = Task { [weak self, weak imageView] in
            do {
                let image = try await task.image
                guard !Task.isCancelled, let self, let imageView else { return }
                let activeFingerprint = isSideA ? self.loadedAFingerprint : self.loadedBFingerprint
                guard activeFingerprint == fingerprint else { return }
                imageView.image = image
            } catch {
                // 已取消或解码失败
            }
        }
    }

    @objc
    private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard bounds.width > 0 else { return }
        switch gesture.state {
        case .began:
            isInteracting = true
            activeResetAnimator?.stopAnimation(true)
            activeResetAnimator = nil
            sideAClipMaskLayer.removeAnimation(forKey: "splitMaskReset")
            let next = min(0.95, max(0.05, gesture.location(in: self).x / bounds.width))
            currentRatio = next
            applyDividerLayout(for: next, disableImplicitLayerActions: true)

        case .changed:
            let next = min(0.95, max(0.05, gesture.location(in: self).x / bounds.width))
            currentRatio = next
            applyDividerLayout(for: next, disableImplicitLayerActions: true)

        case .ended, .cancelled, .failed:
            isInteracting = false
            onCommitRatio?(currentRatio)

        default:
            break
        }
    }

    @objc
    private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        updateSplitRatio(0.5, animated: true, reduceMotion: reduceMotion)
        onCommitRatio?(0.5)
    }
}
