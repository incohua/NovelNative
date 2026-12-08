import Foundation
import Observation
import UIKit

/// 隔离全屏大图预览内的实时页码与缩放态：
/// 横滑切图时只刷新预览自身，不回写 `GalleryView`，退出时供 iOS 26 动态 Zoom 转场定位目标 Cell。
@MainActor
@Observable
final class GalleryViewerSessionState {
    /// 已停稳页面的作品 ID，用于驱动底栏按钮与收藏/标签展示（仅在翻页停稳或增删切换时更新，避免高速横滑初帧触发 SwiftUI 重算）。
    var currentRecordID: UUID?
    var isZoomed = false

    /// 供 UIKit 宿主顶栏 `⋯` 菜单原位唤起半屏「生成信息」或「标签编辑」的桥接请求 ID。
    var requestedMetadataRecordID: UUID?
    var requestedTagEditorRecordID: UUID?

    /// 供原生动态 Zoom 退出转场实时定位目标网格 Cell 的作品 ID（`scrollViewWillEndDragging` 即刻更新，不触发 `@Observable` 视图刷新）。
    @ObservationIgnored
    var zoomTargetRecordID: UUID?

    /// 实时查询当前可见大图 `UIImageView` 在目标坐标系中的渲染区域（兼容 iPad Inspector 展开压缩画布宽度）。
    @ObservationIgnored
    var currentImageFrameInView: ((UIView) -> CGRect?)?

    init(currentRecordID: UUID? = nil) {
        self.currentRecordID = currentRecordID
        self.zoomTargetRecordID = currentRecordID
    }
}
