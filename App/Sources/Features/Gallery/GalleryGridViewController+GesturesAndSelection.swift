import UIKit

private enum AutoScrollMetrics {
    static let edgeZoneHeight: CGFloat = 68
    static let maxPointsPerSecond: CGFloat = 620
}

extension GalleryGridViewController {
    // MARK: - UIScrollViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        hasUserScrolled = true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        scheduleVisibleDateRangeReport()
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        hasUserScrolled = false
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pinchGesture {
            return !items.isEmpty && !isDragSelecting
        }
        if gestureRecognizer === dragSelectPanGesture {
            guard isSelecting, !items.isEmpty, !isPinching else { return false }
            let translation = dragSelectPanGesture.translation(in: collectionView)
            let velocity = dragSelectPanGesture.velocity(in: collectionView)
            let dx = abs(translation.x)
            let dy = abs(translation.y)
            let vx = abs(velocity.x)
            let vy = abs(velocity.y)
            let isHorizontal = (dx > 4 && dx > dy * 1.15) || (vx > 20 && vx > vy * 1.15)
            guard isHorizontal else { return false }

            let currentPoint = dragSelectPanGesture.location(in: collectionView)
            let startPoint = CGPoint(
                x: currentPoint.x - translation.x,
                y: currentPoint.y - translation.y
            )
            guard
                let anchorIndexPath =
                    collectionView.indexPathForItem(at: startPoint)
                    ?? collectionView.indexPathForItem(at: currentPoint),
                let anchorID = dataSource.itemIdentifier(for: anchorIndexPath)
            else {
                return false
            }
            pendingDragAnchorItemID = anchorID
            return true
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === dragSelectPanGesture
            && otherGestureRecognizer === collectionView.panGestureRecognizer
        {
            return isSelecting
        }
        return false
    }

    // MARK: - Pinch-to-Zoom & Scroll Anchor Preservation

    @objc
    func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard !items.isEmpty, !isDragSelecting else { return }
            isPinching = true
            selectionFeedback.prepare()
            let anchor = captureAnchor(near: gesture.location(in: collectionView))
            activePinchAnchorItemID = anchor?.id
            activePinchAnchorViewportY = anchor?.viewportY

        case .changed:
            guard isPinching else { return }
            if let nextLevel = gridZoomLevel.stepped(forPinchScale: gesture.scale) {
                if activePinchAnchorItemID == nil {
                    let anchor = captureAnchor(near: gesture.location(in: collectionView))
                    activePinchAnchorItemID = anchor?.id
                    activePinchAnchorViewportY = anchor?.viewportY
                }
                pendingAnchorItemID = activePinchAnchorItemID
                pendingAnchorViewportY = activePinchAnchorViewportY
                gesture.scale = 1.0
                resetPinchVisualScale(animated: true)
                selectionFeedback.selectionChanged()
                selectionFeedback.prepare()
                onGridZoomLevelChanged(nextLevel)
            } else if !UIAccessibility.isReduceMotionEnabled {
                // 跨档前的实时阻尼缩放反馈，避免双指捏合过程僵死无反馈
                let clamped = min(max(gesture.scale, 0.72), 1.35)
                let dampedScale = 1.0 + (clamped - 1.0) * 0.16
                collectionView.transform = CGAffineTransform(scaleX: dampedScale, y: dampedScale)
            }

        case .ended, .cancelled, .failed:
            endPinchSession()

        default:
            break
        }
    }

    func endPinchSession() {
        isPinching = false
        activePinchAnchorItemID = nil
        activePinchAnchorViewportY = nil
        resetPinchVisualScale(animated: true)
    }

    private func resetPinchVisualScale(animated: Bool) {
        guard collectionView.transform != .identity else { return }
        if !animated || UIAccessibility.isReduceMotionEnabled {
            collectionView.transform = .identity
            return
        }
        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            usingSpringWithDamping: 0.88,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction]
        ) {
            self.collectionView.transform = .identity
        }
    }

    private func captureAnchor(near point: CGPoint) -> (id: UUID, viewportY: CGFloat)? {
        if let indexPath = collectionView.indexPathForItem(at: point),
            let id = dataSource.itemIdentifier(for: indexPath),
            let attributes = collectionView.layoutAttributesForItem(at: indexPath)
        {
            return (id, clampedViewportY(attributes.frame.midY - collectionView.contentOffset.y))
        }

        var bestMatch: (id: UUID, viewportY: CGFloat, distanceSquared: CGFloat)?
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard
                let id = dataSource.itemIdentifier(for: indexPath),
                let attributes = collectionView.layoutAttributesForItem(at: indexPath)
            else {
                continue
            }
            let distanceSquared = Self.squaredDistance(from: point, to: attributes.frame)
            if bestMatch == nil || distanceSquared < bestMatch?.distanceSquared ?? .greatestFiniteMagnitude {
                bestMatch = (
                    id,
                    clampedViewportY(attributes.frame.midY - collectionView.contentOffset.y),
                    distanceSquared
                )
            }
        }
        return bestMatch.map { ($0.id, $0.viewportY) }
    }

    func captureTopVisibleAnchor() {
        let topProbePoint = CGPoint(
            x: collectionView.bounds.midX,
            y: collectionView.contentOffset.y + collectionView.adjustedContentInset.top + 24
        )
        if let anchor = captureAnchor(near: topProbePoint) {
            pendingAnchorItemID = anchor.id
            pendingAnchorViewportY = anchor.viewportY
        }
    }

    private func clampedViewportY(_ rawY: CGFloat) -> CGFloat {
        let minY = additionalTopInset
        let maxY = max(minY, collectionView.bounds.height - additionalBottomInset)
        return min(max(rawY, minY), maxY)
    }

    func restoreAnchorScrollPosition(animated: Bool) {
        defer {
            pendingAnchorItemID = nil
            pendingAnchorViewportY = nil
        }
        guard
            let anchorID = pendingAnchorItemID,
            let indexPath = dataSource.indexPath(for: anchorID),
            let attributes = collectionView.layoutAttributesForItem(at: indexPath)
        else {
            return
        }
        let fallbackViewportY =
            additionalTopInset
            + max(0, collectionView.bounds.height - additionalTopInset - additionalBottomInset) * 0.35
        let desiredViewportY = pendingAnchorViewportY ?? fallbackViewportY
        let targetOffsetY = attributes.frame.midY - desiredViewportY
        let minOffsetY = -collectionView.adjustedContentInset.top
        let maxOffsetY = max(
            minOffsetY,
            collectionView.contentSize.height
                + collectionView.adjustedContentInset.bottom
                - collectionView.bounds.height
        )
        let clampedY = min(max(targetOffsetY, minOffsetY), maxOffsetY)
        collectionView.setContentOffset(
            CGPoint(x: collectionView.contentOffset.x, y: clampedY),
            animated: animated
        )
    }

    // MARK: - Drag-to-Select & Edge Auto-Scroll

    @objc
    func handleDragSelectPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard isSelecting else { return }
            let touchInCollection = gesture.location(in: collectionView)
            let touchInView = gesture.location(in: view)
            guard let anchorID = pendingDragAnchorItemID ?? itemID(nearestTo: touchInCollection) else {
                return
            }
            pendingDragAnchorItemID = nil
            isDragSelecting = true
            dragAnchorItemID = anchorID
            dragBaselineSelection = selectedIDs
            dragTargetSelecting = !dragBaselineSelection.contains(anchorID)
            dragLastHoveredItemID = nil
            dragLastTouchPointInView = touchInView
            selectionFeedback.prepare()

            let currentID = itemID(nearestTo: touchInCollection) ?? anchorID
            applyDragSelection(to: currentID)
            updateAutoScroll(for: touchInView)

        case .changed:
            guard isDragSelecting else { return }
            let touchInView = gesture.location(in: view)
            dragLastTouchPointInView = touchInView
            let touchInCollection = gesture.location(in: collectionView)
            if let currentID = itemID(nearestTo: touchInCollection) {
                applyDragSelection(to: currentID)
            }
            updateAutoScroll(for: touchInView)

        case .ended, .cancelled, .failed:
            endDragSelection()

        default:
            break
        }
    }

    private func applyDragSelection(to currentID: UUID) {
        guard let anchorID = dragAnchorItemID, currentID != dragLastHoveredItemID else {
            return
        }
        dragLastHoveredItemID = currentID
        let previousSelection = selectedIDs
        let changed = onApplySelectionRange(
            anchorID,
            currentID,
            dragBaselineSelection,
            dragTargetSelecting
        )
        guard changed else { return }

        let nextSelection = model.selectedIDs
        let deltaIDs = previousSelection.symmetricDifference(nextSelection)
        updateSelectedIDsForDrag(nextSelection)
        if !deltaIDs.isEmpty {
            refreshVisibleCells(matching: deltaIDs, animated: false)
        }
        if previousSelection.count != nextSelection.count {
            selectionFeedback.selectionChanged()
            selectionFeedback.prepare()
        }
    }

    private func updateAutoScroll(for pointInView: CGPoint) {
        let visibleTop = additionalTopInset
        let visibleBottom = view.bounds.height - additionalBottomInset
        let edgeZone = AutoScrollMetrics.edgeZoneHeight

        if pointInView.y < visibleTop + edgeZone {
            let progress = min(1, max(0, (visibleTop + edgeZone - pointInView.y) / edgeZone))
            autoScrollVelocity = -AutoScrollMetrics.maxPointsPerSecond * progress * progress
        } else if pointInView.y > visibleBottom - edgeZone {
            let progress = min(1, max(0, (pointInView.y - (visibleBottom - edgeZone)) / edgeZone))
            autoScrollVelocity = AutoScrollMetrics.maxPointsPerSecond * progress * progress
        } else {
            autoScrollVelocity = 0
        }

        if abs(autoScrollVelocity) > 0.5 {
            startAutoScrollIfNeeded()
        } else {
            stopAutoScroll()
        }
    }

    private func startAutoScrollIfNeeded() {
        guard autoScrollDisplayLink == nil else { return }
        lastAutoScrollTimestamp = 0
        let proxy = DisplayLinkProxy { [weak self] link in
            guard let self else {
                link.invalidate()
                return
            }
            self.handleAutoScrollTick(link)
        }
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        autoScrollDisplayLink = link
    }

    private func stopAutoScroll() {
        autoScrollDisplayLink?.invalidate()
        autoScrollDisplayLink = nil
        autoScrollVelocity = 0
        lastAutoScrollTimestamp = 0
    }

    private func handleAutoScrollTick(_ link: CADisplayLink) {
        guard isDragSelecting, abs(autoScrollVelocity) > 0.5 else {
            stopAutoScroll()
            return
        }
        if lastAutoScrollTimestamp == 0 {
            lastAutoScrollTimestamp = link.timestamp
            return
        }
        let dt = min(link.timestamp - lastAutoScrollTimestamp, 1.0 / 20.0)
        lastAutoScrollTimestamp = link.timestamp

        let minOffsetY = -collectionView.adjustedContentInset.top
        let maxOffsetY = max(
            minOffsetY,
            collectionView.contentSize.height
                + collectionView.adjustedContentInset.bottom
                - collectionView.bounds.height
        )
        let targetY = collectionView.contentOffset.y + autoScrollVelocity * CGFloat(dt)
        let clampedY = min(max(targetY, minOffsetY), maxOffsetY)
        guard abs(clampedY - collectionView.contentOffset.y) > 0.1 else { return }

        collectionView.contentOffset = CGPoint(x: collectionView.contentOffset.x, y: clampedY)
        let pointInCollection = collectionView.convert(dragLastTouchPointInView, from: view)
        if let currentID = itemID(nearestTo: pointInCollection) {
            applyDragSelection(to: currentID)
        }
    }

    func endDragSelection() {
        stopAutoScroll()
        isDragSelecting = false
        pendingDragAnchorItemID = nil
        dragAnchorItemID = nil
        dragBaselineSelection = []
        dragLastHoveredItemID = nil
    }

    private func itemID(nearestTo point: CGPoint) -> UUID? {
        if let exactIndexPath = collectionView.indexPathForItem(at: point),
            let id = dataSource.itemIdentifier(for: exactIndexPath)
        {
            return id
        }
        var bestMatch: (id: UUID, distanceSquared: CGFloat)?
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard
                let id = dataSource.itemIdentifier(for: indexPath),
                let attributes = collectionView.layoutAttributesForItem(at: indexPath)
            else {
                continue
            }
            let distanceSquared = Self.squaredDistance(from: point, to: attributes.frame)
            if bestMatch == nil || distanceSquared < bestMatch?.distanceSquared ?? .greatestFiniteMagnitude {
                bestMatch = (id, distanceSquared)
            }
        }
        return bestMatch?.id
    }

    // MARK: - Visible Date Range Tracking

    /// 把可见日期范围的重算合并到下一个主队列周期：避免在 SwiftUI 视图更新期间同步改状态，
    /// 同一帧内的滚动、布局与快照应用只触发一次。
    func scheduleVisibleDateRangeReport() {
        guard !isVisibleDateRangeReportScheduled else { return }
        isVisibleDateRangeReportScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isVisibleDateRangeReportScheduled = false
            self.reportVisibleDateRange()
        }
    }

    func reportVisibleDateRange() {
        let range = computeVisibleDateRange()
        let calendar = Calendar.current
        let dayRange: ClosedRange<Date>? = range.map {
            let startDay = calendar.startOfDay(for: $0.lowerBound)
            let endDay = calendar.startOfDay(for: $0.upperBound)
            return startDay <= endDay ? startDay...endDay : endDay...startDay
        }
        guard !hasReportedVisibleDateRange || dayRange != lastReportedVisibleDayRange else { return }
        hasReportedVisibleDateRange = true
        lastReportedVisibleDayRange = dayRange
        onVisibleDateRangeChanged(range)
    }

    /// 取真正落在顶栏与底栏之间可视区域内的条目，返回其最早到最晚的 `createdAt`。
    private func computeVisibleDateRange() -> ClosedRange<Date>? {
        guard isViewLoaded, collectionView.bounds.height > 0 else { return nil }
        let visibleMinY = collectionView.contentOffset.y + collectionView.contentInset.top
        let visibleMaxY =
            collectionView.contentOffset.y + collectionView.bounds.height - collectionView.contentInset.bottom
        var earliest: Date?
        var latest: Date?
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard
                let attributes = collectionView.layoutAttributesForItem(at: indexPath),
                attributes.frame.maxY > visibleMinY,
                attributes.frame.minY < visibleMaxY,
                let id = dataSource.itemIdentifier(for: indexPath),
                let createdAt = itemsByID[id]?.createdAt
            else {
                continue
            }
            if earliest.map({ createdAt < $0 }) ?? true { earliest = createdAt }
            if latest.map({ createdAt > $0 }) ?? true { latest = createdAt }
        }
        guard let earliest, let latest else { return nil }
        return earliest...latest
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

private final class DisplayLinkProxy: NSObject {
    private let onTick: (CADisplayLink) -> Void

    init(onTick: @escaping (CADisplayLink) -> Void) {
        self.onTick = onTick
    }

    @objc
    func tick(_ link: CADisplayLink) {
        onTick(link)
    }
}
