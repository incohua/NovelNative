import Foundation
import NovelCore
import SwiftUI

/// 本地超分功能面向用户的简洁场景化文案与错误映射（严禁在主界面堆砌底层架构黑话）。
enum LocalUpscaleLabels {
    static func presetTitle(_ preset: LocalUpscalePreset) -> LocalizedStringKey {
        switch preset {
        case .animeFast:
            "动漫 · 极速"
        case .animeQuality:
            "动漫 · 精细"
        case .photoFast:
            "写实风景 · 极速"
        case .photoQuality:
            "写实风景 · 精细"
        }
    }

    static func denoiseTitle(_ level: LocalUpscaleDenoiseLevel) -> LocalizedStringKey {
        switch level {
        case .off:
            "关"
        case .light:
            "轻"
        case .medium:
            "中"
        case .strong:
            "强"
        }
    }

    static func modelDisplayName(_ id: LocalUpscalerModelID) -> String {
        switch id {
        case .hfa2kSpan2x:
            String(localized: "动漫极速 2x")
        case .nomosUniSpan4x:
            String(localized: "通用极速 4x")
        case .animeSharpV4Fast2x:
            String(localized: "动漫精细 2x")
        case .ultraSharpV2Lite4x:
            String(localized: "全能精细 4x")
        case .nomosWebPhotoRealPLKSR4x:
            String(localized: "写实精细 4x")
        case .fbcnnDenoise1x:
            String(localized: "通用去噪")
        }
    }

    static func stageTitle(_ stage: LocalUpscaleStage) -> String {
        switch stage {
        case .denoising:
            String(localized: "去噪中")
        case .upscaling:
            String(localized: "放大中")
        case .encoding:
            String(localized: "导出中")
        }
    }

    static func errorMessage(for error: LocalUpscalerModelError) -> String {
        switch error {
        case .networkFailed:
            String(localized: "网络异常，模型下载失败")
        case .downloadInterrupted:
            String(localized: "下载中断，请重试")
        case .httpFailed(let code):
            String(localized: "模型下载失败（HTTP \(code)）")
        case .checksumMismatch:
            String(localized: "模型校验未通过，请重新下载")
        case .invalidArchive:
            String(localized: "模型压缩包损坏，请重新下载")
        case .ioFailed:
            String(localized: "保存模型文件失败，请检查可用存储空间")
        case .cancelled:
            String(localized: "已取消下载")
        }
    }

    static func errorMessage(for error: LocalUpscaleError) -> String {
        switch error {
        case .exceedsDeviceLimit:
            String(localized: "输出分辨率超出当前设备内存上限")
        case .invalidSourceImage:
            String(localized: "无法读取原图数据")
        case .modelNotInstalled:
            String(localized: "所选模型尚未下载")
        case .modelDownloadFailed(let modelError):
            errorMessage(for: modelError)
        case .modelCompilationFailed:
            String(localized: "本地模型准备失败，请重试或重新下载")
        case .inferenceFailed:
            String(localized: "本地放大计算失败，请重试")
        case .outputEncodingFailed:
            String(localized: "保存高清图像失败")
        case .cancelled:
            String(localized: "已取消放大")
        }
    }
}
