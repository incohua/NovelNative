// swift-tools-version: 6.0
// 保持 6.0：只装命令行工具（Swift 6.1）的机器也要能 `make core-test`。

import PackageDescription

let package = Package(
    name: "NovelCore",
    platforms: [
        .iOS("26.0"),
        // macOS 仅用于在本机用 `swift test` 跑核心层测试，不发布 macOS 版本。
        .macOS(.v15),
    ],
    products: [
        .library(name: "NovelCore", targets: ["NovelCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.21"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/MacPaw/OpenAI.git", from: "0.6.0"),
    ],
    targets: [
        .target(
            name: "NovelCore",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "OpenAI", package: "OpenAI"),
            ],
            linkerSettings: [
                .linkedFramework("CoreFoundation")
            ]
        ),
        .testTarget(
            name: "NovelCoreTests",
            dependencies: ["NovelCore"],
            resources: [.process("Fixtures")]
        ),
    ]
)
