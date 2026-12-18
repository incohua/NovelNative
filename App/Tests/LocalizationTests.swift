import Foundation
import Testing

@testable import NovelNative

@MainActor
struct LocalizationTests {
    @Test("应用包声明支持简体中文与英文，且完整编译 en.lproj 本地化词表")
    func bundleIncludesEnglishAndSimplifiedChineseLocalizations() throws {
        let localizations = Bundle.main.localizations
        #expect(localizations.contains("zh-Hans"))
        #expect(localizations.contains("en"))

        let enLprojPath = try #require(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let enBundle = try #require(Bundle(path: enLprojPath))

        let expectedPairs: [(String, String)] = [
            // 生成页与近期新能力
            ("生成", "Generate"),
            ("描述画面…", "Describe the scene…"),
            ("开始生成", "Start Generating"),
            ("图生图", "Img2Img"),
            ("局部重绘", "Inpaint"),
            ("生成张数", "Sample Count"),
            ("画面增强", "Enhance"),
            ("画面精修", "Refine"),
            ("精准参考", "Precise Reference"),
            ("风格参考图", "Style References"),
            ("涂鸦画布", "Sketch Canvas"),
            ("区域遮罩", "Region Mask"),
            ("看图反推", "Image to Prompt"),
            ("透明背景", "Transparent Background"),
            ("引号自动文字渲染", "Auto Text Rendering"),
            ("自动归一化强度", "Normalize Reference Strength"),
            ("AI 指令", "AI Prompts"),
            ("多角色…", "Multi-Character…"),
            ("平台默认增强", "Platform Defaults"),
            ("编辑参数预设", "Edit Parameter Preset"),
            // 图库页
            ("图库", "Gallery"),
            ("全部", "All"),
            ("收藏", "Favorites"),
            ("生成信息", "Generation Info"),
            ("画风配方", "Style Recipe"),
            ("同款生成", "Reuse Parameters"),
            ("删除这张作品？", "Delete This Artwork?"),
            // 配方页
            ("配方", "Recipes"),
            ("新建配方", "New Recipe"),
            ("应用并去生成", "Apply & Generate"),
            ("分享配方卡", "Share Recipe Card"),
            // 设置与关于页
            ("设置", "Settings"),
            ("关于", "About"),
            ("隐私说明", "Privacy Notice"),
            ("词库与预测", "Tag Catalog & Predictions"),
            ("开源许可与数据致谢", "Open-Source Licenses & Acknowledgements"),
            ("报告问题", "Report a Bug"),
            ("功能建议", "Feature Request"),
            // 诊断与错误文案
            ("导出脱敏诊断报告", "Export Sanitized Diagnostics"),
            ("脱敏诊断报告", "Sanitized Diagnostics"),
            ("正在整理脱敏诊断信息…", "Preparing sanitized diagnostics…"),
            ("请先配置 API Token", "Configure your API Token first"),
            ("Token 无效或已过期", "Token is invalid or expired"),
            ("余额或点数不足", "Insufficient Anlas balance"),
        ]

        for (key, expectedEnglish) in expectedPairs {
            let localized = enBundle.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
            #expect(localized == expectedEnglish, "Key \(key) expected \(expectedEnglish), got \(localized)")
        }

        let photoPermissionEn = enBundle.localizedString(
            forKey: "NSPhotoLibraryAddUsageDescription",
            value: "__MISSING__",
            table: "InfoPlist"
        )
        #expect(photoPermissionEn == "Save generated images to your photo library")
    }

    @Test("编译后的 en.lproj/Localizable.strings 英文译文完整非空且不包含未翻译的中文词条")
    func compiledEnglishStringsTableHasNoUntranslatedChineseEntries() throws {
        let enLprojPath = try #require(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let stringsURL = URL(fileURLWithPath: enLprojPath).appendingPathComponent("Localizable.strings")
        let dictionary = try #require(NSDictionary(contentsOf: stringsURL) as? [String: String])

        #expect(dictionary.count >= 700, "已编译英文词表条目异常偏少：\(dictionary.count)")

        let containsCJK: (String) -> Bool = { value in
            value.unicodeScalars.contains { scalar in
                (0x4E00...0x9FFF).contains(scalar.value)
            }
        }
        // 允许在英文语境下保留中文示例或语言自称的极少数白名单键
        let allowedCJKValues: Set<String> = ["简体中文"]

        var untranslated: [String] = []
        for (key, value) in dictionary where !key.isEmpty {
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                untranslated.append("\(key) => <empty>")
            } else if containsCJK(key) && containsCJK(value) && !allowedCJKValues.contains(value) {
                untranslated.append("\(key) => \(value)")
            }
        }
        #expect(
            untranslated.isEmpty,
            "发现未翻译或含中文残留的英文词条（共 \(untranslated.count) 条）：\(untranslated.prefix(10).joined(separator: "; "))"
        )
    }
}
