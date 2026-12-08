import Nuke
import SwiftUI
import UIKit

/// 基于系统原生 `ZoomableScrollContainerView` 与 `GalleryImagePipeline.shared` 的内存字节图像预览组件（用于生图页实时灯箱），
/// 复用与 `DataImageView` 相同的 Nuke 请求与像素上限，消除打开灯箱时的双份全尺寸解码。
struct ZoomableImageView: UIViewRepresentable {
    let data: Data
    var maxPixelSize: Int = GalleryImagePipeline.defaultFullImageMaxPixelSize
    var onSingleTap: (() -> Void)?
    var onSwipeUp: (() -> Void)?
    var onImageReady: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onSingleTap: onSingleTap,
            onSwipeUp: onSwipeUp,
            onImageReady: onImageReady
        )
    }

    func makeUIView(context: Context) -> ZoomableScrollContainerView {
        let scrollView = ZoomableScrollContainerView()
        scrollView.onSingleTap = { [weak coordinator = context.coordinator] in
            coordinator?.onSingleTap?()
        }
        scrollView.onSwipeUp = { [weak coordinator = context.coordinator] in
            coordinator?.onSwipeUp?()
        }
        context.coordinator.scrollView = scrollView
        context.coordinator.updateImageData(data, maxPixelSize: maxPixelSize)
        return scrollView
    }

    func updateUIView(_ uiView: ZoomableScrollContainerView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onSwipeUp = onSwipeUp
        context.coordinator.onImageReady = onImageReady
        context.coordinator.updateImageData(data, maxPixelSize: maxPixelSize)
    }

    static func dismantleUIView(_ uiView: ZoomableScrollContainerView, coordinator: Coordinator) {
        coordinator.cancelDecode()
        uiView.setImage(nil, resetZoom: false)
    }

    final class Coordinator {
        private struct RenderKey: Equatable {
            let fingerprint: DataFingerprint
            let maxPixelSize: Int
        }

        weak var scrollView: ZoomableScrollContainerView?
        var onSingleTap: (() -> Void)?
        var onSwipeUp: (() -> Void)?
        var onImageReady: (() -> Void)?

        private var lastRenderKey: RenderKey?
        private var imageTask: ImageTask?
        private var loadTask: Task<Void, Never>?

        init(
            onSingleTap: (() -> Void)?,
            onSwipeUp: (() -> Void)?,
            onImageReady: (() -> Void)?
        ) {
            self.onSingleTap = onSingleTap
            self.onSwipeUp = onSwipeUp
            self.onImageReady = onImageReady
        }

        func cancelDecode() {
            imageTask?.cancel()
            imageTask = nil
            loadTask?.cancel()
            loadTask = nil
        }

        func updateImageData(_ data: Data, maxPixelSize: Int) {
            let renderKey = RenderKey(
                fingerprint: DataFingerprint(data: data),
                maxPixelSize: maxPixelSize
            )
            guard lastRenderKey != renderKey else { return }
            lastRenderKey = renderKey
            cancelDecode()

            guard !data.isEmpty else {
                scrollView?.setImage(nil, resetZoom: true)
                return
            }

            let request = DataImageView.makeRequest(data: data, maxPixelSize: maxPixelSize)
            if let cached = GalleryImagePipeline.shared.cache[request] {
                scrollView?.setImage(cached.image, resetZoom: true)
                onImageReady?()
                return
            }

            let task = GalleryImagePipeline.shared.imageTask(with: request)
            imageTask = task
            loadTask = Task { [weak self] in
                do {
                    let image = try await task.image
                    guard !Task.isCancelled, let self, self.lastRenderKey == renderKey else {
                        return
                    }
                    self.scrollView?.setImage(image, resetZoom: true)
                    self.onImageReady?()
                } catch {
                    // 任务取消或解码失败时保持当前状态，不覆盖后续页面
                }
            }
        }
    }
}

private struct DataFingerprint: Equatable {
    let count: Int
    let head: Data
    let mid: Data
    let tail: Data

    init(data: Data) {
        let count = data.count
        self.count = count
        let sampleLength = 64
        if count <= sampleLength * 3 {
            self.head = data
            self.mid = Data()
            self.tail = Data()
        } else {
            let headEnd = data.index(data.startIndex, offsetBy: sampleLength)
            let midStart = data.index(data.startIndex, offsetBy: (count - sampleLength) / 2)
            let midEnd = data.index(midStart, offsetBy: sampleLength)
            let tailStart = data.index(data.endIndex, offsetBy: -sampleLength)
            self.head = Data(data[..<headEnd])
            self.mid = Data(data[midStart..<midEnd])
            self.tail = Data(data[tailStart...])
        }
    }
}

#Preview {
    ZoomableImageView(data: Data())
        .background(.black)
}
