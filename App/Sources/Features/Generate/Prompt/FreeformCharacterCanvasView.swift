import NovelCore
import SwiftUI
import UIKit

/// V5 自由归一化坐标 UIKit 拖拽画布：
/// 下沉至原生 UIKit `UIView` + `CAShapeLayer` + `UIPanGestureRecognizer`：
/// 1. 命中角色圆点后由手势代理精准接管拖拽，不再与外层 `Form` 竖向滚动冲突；
/// 2. 拖动期间在 UIKit 120Hz 原地更新圆点中心坐标，零 SwiftUI 整表单重绘（避免重绘 22 位角色 × 双输入框）；
/// 3. 轻点画布空白处移动当前选中角色，抬手一次性回写坐标至 Draft。
struct FreeformCharacterCanvasView: View {
    let characters: [CharacterPrompt]
    let selectedCharacterID: UUID?
    let aspectRatio: Double
    let isDisabled: Bool
    let onSelect: (UUID) -> Void
    let onMove: (UUID, Double, Double) -> Void

    var body: some View {
        let safeAspect = min(max(aspectRatio, 0.4), 2.5)
        FreeformCharacterCanvasRepresentable(
            characters: characters,
            selectedCharacterID: selectedCharacterID,
            isDisabled: isDisabled,
            onSelect: onSelect,
            onMove: onMove
        )
        .aspectRatio(safeAspect, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: 232)
    }
}

private struct FreeformCharacterCanvasRepresentable: UIViewRepresentable {
    let characters: [CharacterPrompt]
    let selectedCharacterID: UUID?
    let isDisabled: Bool
    let onSelect: (UUID) -> Void
    let onMove: (UUID, Double, Double) -> Void

    func makeUIView(context: Context) -> FreeformCharacterCanvasUIView {
        let view = FreeformCharacterCanvasUIView()
        view.onSelect = onSelect
        view.onMove = onMove
        view.update(
            characters: characters,
            selectedCharacterID: selectedCharacterID,
            isDisabled: isDisabled
        )
        return view
    }

    func updateUIView(_ uiView: FreeformCharacterCanvasUIView, context: Context) {
        uiView.onSelect = onSelect
        uiView.onMove = onMove
        uiView.update(
            characters: characters,
            selectedCharacterID: selectedCharacterID,
            isDisabled: isDisabled
        )
    }
}

private final class FreeformCharacterCanvasUIView: UIView, UIGestureRecognizerDelegate {
    var onSelect: ((UUID) -> Void)?
    var onMove: ((UUID, Double, Double) -> Void)?

    private struct MarkerModel: Equatable {
        let id: UUID
        let index: Int
        let x: Double
        let y: Double
        let isSelected: Bool
    }

    private let gridLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.fillColor = UIColor.clear.cgColor
        layer.lineWidth = 0.5
        return layer
    }()

    private let borderLayer: CAShapeLayer = {
        let layer = CAShapeLayer()
        layer.fillColor = UIColor.clear.cgColor
        layer.lineWidth = 1.0
        return layer
    }()

    private var models: [MarkerModel] = []
    private var selectedCharacterID: UUID?
    private var isCanvasDisabled = false
    private var markerViewsByID: [UUID: CharacterMarkerDotView] = [:]

    private var draggingCharacterID: UUID?
    private var dragStartNormalized: CGPoint = .zero
    private var dragDidMove = false

    private lazy var panGesture: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        gesture.maximumNumberOfTouches = 1
        gesture.delegate = self
        return gesture
    }()

    private lazy var tapGesture: UITapGestureRecognizer = {
        let gesture = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        gesture.require(toFail: panGesture)
        return gesture
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .tertiarySystemFill
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        clipsToBounds = true

        layer.addSublayer(gridLayer)
        layer.addSublayer(borderLayer)
        updateStrokeColors()

        addGestureRecognizer(panGesture)
        addGestureRecognizer(tapGesture)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.updateStrokeColors()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gridLayer.frame = bounds
        borderLayer.frame = bounds

        let gridPath = UIBezierPath()
        for step in [1.0 / 3.0, 2.0 / 3.0] {
            let x = bounds.width * step
            let y = bounds.height * step
            gridPath.move(to: CGPoint(x: x, y: 0))
            gridPath.addLine(to: CGPoint(x: x, y: bounds.height))
            gridPath.move(to: CGPoint(x: 0, y: y))
            gridPath.addLine(to: CGPoint(x: bounds.width, y: y))
        }
        gridLayer.path = gridPath.cgPath
        borderLayer.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 14).cgPath
        CATransaction.commit()

        layoutAllMarkers()
    }

    func update(characters: [CharacterPrompt], selectedCharacterID: UUID?, isDisabled: Bool) {
        self.selectedCharacterID = selectedCharacterID
        self.isCanvasDisabled = isDisabled
        self.isUserInteractionEnabled = !isDisabled
        alpha = isDisabled ? 0.65 : 1.0

        let nextModels = characters.enumerated().map { index, character in
            MarkerModel(
                id: character.id,
                index: index,
                x: character.center.x,
                y: character.center.y,
                isSelected: character.id == selectedCharacterID
            )
        }
        guard nextModels != models else { return }
        models = nextModels

        let validIDs = Set(nextModels.map(\.id))
        for (id, view) in markerViewsByID where !validIDs.contains(id) {
            view.removeFromSuperview()
            markerViewsByID.removeValue(forKey: id)
        }

        for model in nextModels {
            let marker: CharacterMarkerDotView
            if let existing = markerViewsByID[model.id] {
                marker = existing
            } else {
                marker = CharacterMarkerDotView()
                addSubview(marker)
                markerViewsByID[model.id] = marker
            }
            marker.configure(
                number: model.index + 1,
                isSelected: model.isSelected,
                coordinateCode: MultiCharacterDraft.freeformCode(
                    for: PromptCoordinates(x: model.x, y: model.y)
                )
            )
            if model.isSelected {
                bringSubviewToFront(marker)
            }
        }
        layoutAllMarkers()
    }

    private func layoutAllMarkers() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        for model in models {
            if model.id == draggingCharacterID {
                continue
            }
            guard let marker = markerViewsByID[model.id] else { continue }
            marker.center = CGPoint(
                x: bounds.width * model.x,
                y: bounds.height * model.y
            )
        }
    }

    private func updateStrokeColors() {
        gridLayer.strokeColor = UIColor.separator.withAlphaComponent(0.42).cgColor
        borderLayer.strokeColor = UIColor.separator.withAlphaComponent(0.55).cgColor
    }

    private func nearestMarkerID(at point: CGPoint, maxRadius: CGFloat = 28) -> UUID? {
        var best: (id: UUID, distSq: CGFloat)?
        let maxSq = maxRadius * maxRadius
        // 选中圆点优先命中
        for model in models.sorted(by: { lhs, rhs in
            if lhs.isSelected != rhs.isSelected { return lhs.isSelected }
            return lhs.index > rhs.index
        }) {
            guard let marker = markerViewsByID[model.id] else { continue }
            let dx = point.x - marker.center.x
            let dy = point.y - marker.center.y
            let distSq = dx * dx + dy * dy
            if distSq <= maxSq {
                if let currentBest = best {
                    if distSq < currentBest.distSq {
                        best = (model.id, distSq)
                    }
                } else {
                    best = (model.id, distSq)
                }
            }
        }
        return best?.id
    }

    private func normalizedPosition(for point: CGPoint) -> (x: Double, y: Double) {
        guard bounds.width > 0, bounds.height > 0 else { return (0.5, 0.5) }
        let x = min(1.0, max(0.0, Double(point.x / bounds.width)))
        let y = min(1.0, max(0.0, Double(point.y / bounds.height)))
        return (x, y)
    }

    // MARK: - UIGestureRecognizerDelegate

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !isCanvasDisabled else { return false }
        if gestureRecognizer === panGesture {
            let location = panGesture.location(in: self)
            return nearestMarkerID(at: location) != nil
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 命中角色圆点拖动时优先于外层 SwiftUI Form / UIScrollView 滚动
        gestureRecognizer === panGesture && otherGestureRecognizer is UIPanGestureRecognizer
    }

    // MARK: - Gesture Actions

    @objc
    private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !isCanvasDisabled, bounds.width > 0, bounds.height > 0 else { return }
        let location = gesture.location(in: self)
        if let hitID = nearestMarkerID(at: location) {
            onSelect?(hitID)
            return
        }
        guard let targetID = selectedCharacterID ?? models.first?.id else { return }
        let normalized = normalizedPosition(for: location)
        if let marker = markerViewsByID[targetID] {
            let duration: TimeInterval = UIAccessibility.isReduceMotionEnabled ? 0.0 : 0.2
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                marker.center = CGPoint(x: self.bounds.width * normalized.x, y: self.bounds.height * normalized.y)
            }
        }
        onMove?(targetID, normalized.x, normalized.y)
    }

    @objc
    private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard !isCanvasDisabled, bounds.width > 0, bounds.height > 0 else { return }
        let location = gesture.location(in: self)

        switch gesture.state {
        case .began:
            guard let hitID = nearestMarkerID(at: location) else { return }
            draggingCharacterID = hitID
            dragDidMove = false
            if let marker = markerViewsByID[hitID] {
                bringSubviewToFront(marker)
                dragStartNormalized = CGPoint(
                    x: marker.center.x / bounds.width,
                    y: marker.center.y / bounds.height
                )
            }
            if hitID != selectedCharacterID {
                onSelect?(hitID)
            }

        case .changed:
            guard let draggingID = draggingCharacterID, let marker = markerViewsByID[draggingID] else { return }
            let clamped = normalizedPosition(for: location)
            marker.center = CGPoint(x: bounds.width * clamped.x, y: bounds.height * clamped.y)
            dragDidMove = true

        case .ended:
            guard let draggingID = draggingCharacterID else { return }
            let clamped = normalizedPosition(for: location)
            draggingCharacterID = nil
            if dragDidMove {
                onMove?(draggingID, clamped.x, clamped.y)
            } else {
                onSelect?(draggingID)
            }

        case .cancelled, .failed:
            if let draggingID = draggingCharacterID, let marker = markerViewsByID[draggingID] {
                marker.center = CGPoint(
                    x: bounds.width * dragStartNormalized.x,
                    y: bounds.height * dragStartNormalized.y
                )
            }
            draggingCharacterID = nil

        default:
            break
        }
    }
}

private final class CharacterMarkerDotView: UIView {
    private let badgeView: UIView = {
        let view = UIView(frame: CGRect(x: 8, y: 8, width: 28, height: 28))
        view.layer.cornerRadius = 14
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOffset = CGSize(width: 0, height: 1)
        view.layer.shadowPath = UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 28, height: 28)).cgPath
        view.isUserInteractionEnabled = false
        return view
    }()

    private let numberLabel: UILabel = {
        let label = UILabel()
        label.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        label.textAlignment = .center
        label.isUserInteractionEnabled = false
        return label
    }()

    private var isSelectedMarker = false

    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        backgroundColor = .clear
        isAccessibilityElement = true
        addSubview(badgeView)
        numberLabel.frame = badgeView.bounds
        badgeView.addSubview(numberLabel)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.applyVisualStyle()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        applyVisualStyle()
    }

    func configure(number: Int, isSelected: Bool, coordinateCode: String) {
        numberLabel.text = number.formatted()
        isSelectedMarker = isSelected
        accessibilityLabel = String(localized: "角色 \(number.formatted()) 位置 \(coordinateCode)")
        applyVisualStyle()
    }

    private func applyVisualStyle() {
        badgeView.backgroundColor = isSelectedMarker ? tintColor : .secondarySystemGroupedBackground
        numberLabel.textColor = isSelectedMarker ? .white : .label
        badgeView.layer.borderColor =
            isSelectedMarker
            ? UIColor.white.withAlphaComponent(0.9).cgColor
            : UIColor.separator.cgColor
        badgeView.layer.borderWidth = isSelectedMarker ? 1.5 : 1.0
        badgeView.layer.shadowOpacity = isSelectedMarker ? 0.22 : 0.12
        badgeView.layer.shadowRadius = isSelectedMarker ? 4 : 2
    }
}
