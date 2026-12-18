import Foundation

/// 开源组件与词库数据源致谢条目模型。
struct AcknowledgementItem: Identifiable, Hashable, Sendable {
    enum Category: Hashable, Sendable {
        case openSourceLibrary
        case tagDataSource
    }

    let id: String
    let name: String
    let category: Category
    let licenseName: String
    let summary: String
    let url: URL
    let licenseText: String

    // swift-format-ignore: NeverForceUnwrap
    static var openSourceLibraries: [AcknowledgementItem] {
        [
            AcknowledgementItem(
                id: "nuke",
                name: "Nuke",
                category: .openSourceLibrary,
                licenseName: "MIT",
                summary: String(localized: "图像异步加载、下采样解码与内存/磁盘缓存框架（Nuke / NukeUI）。"),
                url: URL(string: "https://github.com/kean/Nuke")!,
                licenseText: mitLicenseText(copyright: "Copyright (c) 2015-2025 Alexander Grebenyuk")
            ),
            AcknowledgementItem(
                id: "chtcollectionviewwaterfalllayout",
                name: "CHTCollectionViewWaterfallLayout",
                category: .openSourceLibrary,
                licenseName: "MIT",
                summary: String(localized: "图库原比例网格所用的瀑布流 UICollectionView 布局。"),
                url: URL(string: "https://github.com/chiahsien/CHTCollectionViewWaterfallLayout")!,
                licenseText: mitLicenseText(copyright: "Copyright (c) 2012 Nelson Tai")
            ),
            AcknowledgementItem(
                id: "grdb",
                name: "GRDB.swift",
                category: .openSourceLibrary,
                licenseName: "MIT",
                summary: String(localized: "只读 SQLite FTS5 本地标签词库检索、中文词典与共现图谱查询引擎。"),
                url: URL(string: "https://github.com/groue/GRDB.swift")!,
                licenseText: mitLicenseText(copyright: "Copyright (c) 2015-2025 Gwendal Roué")
            ),
            AcknowledgementItem(
                id: "zipfoundation",
                name: "ZIPFoundation",
                category: .openSourceLibrary,
                licenseName: "MIT",
                summary: String(localized: "NovelAI 图像响应内存 ZIP 归档读取、解包与 CRC32 校验组件。"),
                url: URL(string: "https://github.com/weichsel/ZIPFoundation")!,
                licenseText: mitLicenseText(copyright: "Copyright (c) 2017-2025 Thomas Zoechling")
            ),
            AcknowledgementItem(
                id: "openai",
                name: "OpenAI",
                category: .openSourceLibrary,
                licenseName: "MIT",
                summary: String(localized: "OpenAI 兼容大语言模型客户端 SDK，用于提示词润色、翻译与模型列表获取。"),
                url: URL(string: "https://github.com/MacPaw/OpenAI")!,
                licenseText: mitLicenseText(copyright: "Copyright (c) 2023 MacPaw Way Ltd.")
            ),
            AcknowledgementItem(
                id: "swift-openapi-runtime",
                name: "swift-openapi-runtime",
                category: .openSourceLibrary,
                licenseName: "Apache-2.0",
                summary: String(localized: "Swift OpenAPI 运行时库（MacPaw/OpenAI 传递依赖）。"),
                url: URL(string: "https://github.com/apple/swift-openapi-runtime")!,
                licenseText: apache2LicenseText(
                    project: "The SwiftOpenAPIGenerator Project",
                    copyright: "Copyright 2023 The SwiftOpenAPIGenerator Project"
                )
            ),
            AcknowledgementItem(
                id: "swift-http-types",
                name: "swift-http-types",
                category: .openSourceLibrary,
                licenseName: "Apache-2.0",
                summary: String(localized: "Swift 标准 HTTP 类型库（MacPaw/OpenAI 传递依赖）。"),
                url: URL(string: "https://github.com/apple/swift-http-types")!,
                licenseText: apache2LicenseText(
                    project: "The Swift HTTP Types Project",
                    copyright: "Copyright 2023 The Swift HTTP Types Project"
                )
            ),
        ]
    }

    // swift-format-ignore: NeverForceUnwrap
    static var tagDataSources: [AcknowledgementItem] {
        [
            AcknowledgementItem(
                id: "aaalice-nai-launcher",
                name: "Aaalice_NAI_Launcher",
                category: .tagDataSource,
                licenseName: String(localized: "开源社区项目"),
                summary: String(localized: "提供预构建 Danbooru/e621 完整标签词库、共现预测数据包及自动补全交互参考。"),
                url: URL(string: "https://github.com/Aaalice233/Aaalice_NAI_Launcher")!,
                licenseText: String(
                    localized: "数据与构建方案来自 GitHub 开源项目 Aaalice233/Aaalice_NAI_Launcher，具体许可条款请以原仓库说明为准。"
                )
            ),
            AcknowledgementItem(
                id: "ffdkj-danbooru-zh",
                name: "ffdkj-Danbooru_Tag-Chinese-English-Translation-Table",
                category: .tagDataSource,
                licenseName: String(localized: "社区词典"),
                summary: String(localized: "提供 Danbooru 标签中英对照翻译词典数据包，用于中文搜索与释义展示。"),
                url: URL(string: "https://github.com/ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table")!,
                licenseText: String(
                    localized:
                        "中英标签翻译词典来自社区维护仓库 ffdkj/ffdkj-Danbooru_Tag-Chinese-English-Translation-Table，具体使用条款请以原仓库为准。"
                )
            ),
            AcknowledgementItem(
                id: "danbooru-tag-csv",
                name: "danbooru-tag-csv",
                category: .tagDataSource,
                licenseName: "MIT",
                summary: String(localized: "共现预测数据包的上游 Danbooru 标签 CSV 数据集。"),
                url: URL(string: "https://github.com/newtextdoc1111/danbooru-tag-csv")!,
                licenseText: mitLicenseText(copyright: "Copyright (c) newtextdoc1111")
            ),
            AcknowledgementItem(
                id: "danbooru-api",
                name: "Danbooru API",
                category: .tagDataSource,
                licenseName: String(localized: "公开只读 API"),
                summary: String(localized: "在设置中启用「Danbooru 在线补全」时，用于查询公开标签与关联标签建议。"),
                url: URL(string: "https://danbooru.donmai.us")!,
                licenseText: String(
                    localized: "在线标签与相关标签补全调用 Danbooru 公开只读接口（danbooru.donmai.us），遵循其公开接口使用规范。"
                )
            ),
            AcknowledgementItem(
                id: "phhofm-upscalers",
                name: "Phhofm SPAN & RealPLKSR Models",
                category: .tagDataSource,
                licenseName: "CC-BY-4.0",
                summary: String(
                    localized: "提供 2x-HFA2k-SPAN、4x-NomosUni-SPAN 与 4x-NomosWebPhoto-RealPLKSR 按需离线超分权重。"
                ),
                url: URL(string: "https://github.com/Phhofm/models")!,
                licenseText: String(
                    localized:
                        "权重由 Philip Hofmann (Phhofm) 训练并按 Creative Commons Attribution 4.0 International (CC-BY-4.0) 协议发布，NovelNative 将其转换为 Core ML 包供离线本地超分按需下载。"
                )
            ),
            AcknowledgementItem(
                id: "kim2091-upscalers",
                name: "Kim2091 AnimeSharpV4 & UltraSharpV2 Lite",
                category: .tagDataSource,
                licenseName: "CC-BY-NC-SA-4.0",
                summary: String(
                    localized: "提供 2x-AnimeSharpV4-Fast (RCAN) 与 4x-UltraSharpV2-Lite (RealPLKSR) 按需离线精细超分权重。"),
                url: URL(string: "https://github.com/Kim2091/Kim2091-Models")!,
                licenseText: String(
                    localized:
                        "权重由 Kim2091 训练并按 Creative Commons Attribution-NonCommercial-ShareAlike 4.0 (CC-BY-NC-SA-4.0) 协议发布，仅作为非商用独立模型包供用户按需下载。"
                )
            ),
            AcknowledgementItem(
                id: "fbcnn-denoiser",
                name: "FBCNN",
                category: .tagDataSource,
                licenseName: "Apache-2.0",
                summary: String(localized: "提供可调节强度的 1x-FBCNN 去噪与去压缩伪影前置模型权重。"),
                url: URL(string: "https://github.com/jiaxi-jiang/FBCNN")!,
                licenseText: apache2LicenseText(
                    project: "FBCNN (Jiaxi Jiang, Kai Zhang, Radu Timofte)",
                    copyright: "Copyright (c) 2021 Jiaxi Jiang et al."
                )
            ),
        ]
    }

    private static func mitLicenseText(copyright: String) -> String {
        """
        MIT License

        \(copyright)

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE.
        """
    }

    private static func apache2LicenseText(project: String, copyright: String) -> String {
        """
        Apache License
        Version 2.0, January 2004
        https://www.apache.org/licenses/LICENSE-2.0

        \(copyright) (\(project))

        Licensed under the Apache License, Version 2.0 (the "License");
        you may not use this file except in compliance with the License.
        You may obtain a copy of the License at

            https://www.apache.org/licenses/LICENSE-2.0

        Unless required by applicable law or agreed to in writing, software
        distributed under the License is distributed on an "AS IS" BASIS,
        WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
        See the License for the specific language governing permissions and
        limitations under the License.
        """
    }
}
