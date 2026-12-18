import SwiftUI

/// 自动换行的流式标签布局，通过 `LayoutCache` 复用同宽多阶段测量结果，避免 100+ 标签重复 `sizeThatFits`。
nonisolated struct FlowLayout: Layout {
    struct Cache {
        var cachedMaxWidth: CGFloat = -1
        var cachedSizes: [CGSize] = []
        var cachedArrangementSize: CGSize = .zero
        var cachedOrigins: [CGPoint] = []
    }

    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.cachedMaxWidth = -1
        cache.cachedSizes.removeAll(keepingCapacity: true)
        cache.cachedOrigins.removeAll(keepingCapacity: true)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let layout = arrangeIfNeeded(subviews: subviews, maxWidth: maxWidth, cache: &cache)
        return layout.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let layout = arrangeIfNeeded(subviews: subviews, maxWidth: bounds.width, cache: &cache)
        for (index, origin) in layout.origins.enumerated() where index < subviews.count {
            let measured = index < cache.cachedSizes.count ? cache.cachedSizes[index] : nil
            let itemProposal =
                if let measured {
                    ProposedViewSize(width: measured.width, height: measured.height)
                } else {
                    ProposedViewSize(width: bounds.width, height: nil)
                }
            subviews[index].place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: itemProposal
            )
        }
    }

    private func arrangeIfNeeded(
        subviews: Subviews,
        maxWidth: CGFloat,
        cache: inout Cache
    ) -> (size: CGSize, origins: [CGPoint]) {
        let sameWidth =
            (maxWidth.isInfinite && cache.cachedMaxWidth.isInfinite)
            || abs(cache.cachedMaxWidth - maxWidth) < 0.25
        if sameWidth && cache.cachedOrigins.count == subviews.count && cache.cachedSizes.count == subviews.count {
            return (cache.cachedArrangementSize, cache.cachedOrigins)
        }

        var sizes: [CGSize] = []
        sizes.reserveCapacity(subviews.count)
        var origins: [CGPoint] = []
        origins.reserveCapacity(subviews.count)

        var cursorX: CGFloat = 0
        var cursorY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        let itemProposal = ProposedViewSize(width: maxWidth, height: nil)

        for subview in subviews {
            let size = subview.sizeThatFits(itemProposal)
            sizes.append(size)
            if cursorX > 0 && cursorX + size.width > maxWidth {
                cursorX = 0
                cursorY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: cursorX, y: cursorY))
            cursorX += size.width + horizontalSpacing
            totalWidth = max(totalWidth, cursorX - horizontalSpacing)
            rowHeight = max(rowHeight, size.height)
        }

        let finalHeight = subviews.isEmpty ? 0 : cursorY + rowHeight
        let finalSize = CGSize(width: totalWidth, height: finalHeight)
        cache.cachedMaxWidth = maxWidth
        cache.cachedSizes = sizes
        cache.cachedArrangementSize = finalSize
        cache.cachedOrigins = origins
        return (finalSize, origins)
    }
}
