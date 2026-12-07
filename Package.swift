// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Nanopic",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .executable(name: "Nanopic", targets: ["Nanopic"]),
        // iPad 版（App Store で配る）が使う。エージェント連携は入れない
        .library(name: "NanopicKit", targets: ["NanopicCore", "NanopicUI"]),
        // アプリを起動せずに PSD・作品を読む CLI（試作。docs/research/cli.md）。
        // 名前を nanopic にすると、大文字小文字を区別しないディスクで .build/debug/Nanopic とぶつかるので分ける
        .executable(name: "nanopic-cli", targets: ["NanopicCLI"]),
    ],
    targets: [
        .target(
            name: "NanopicCore",
            swiftSettings: [.unsafeFlags(["-Ounchecked"], .when(configuration: .release))]
        ),
        // エージェント（MCP）向けのツール。コアの描画とは独立しているので、別のモジュールにして並列にビルドする
        .target(
            name: "NanopicAgent",
            dependencies: ["NanopicCore"]
        ),
        // Mac 版と iPad 版で共有する表示部品（Metal の表示、色の選択、スライダー）
        .target(
            name: "NanopicUI",
            dependencies: ["NanopicCore"]
        ),
        .executableTarget(
            name: "Nanopic",
            dependencies: ["NanopicCore", "NanopicAgent", "NanopicUI"]
        ),
        .executableTarget(
            name: "NanopicCLI",
            dependencies: ["NanopicCore", "NanopicAgent"]
        ),
        .testTarget(
            name: "NanopicCoreTests",
            dependencies: ["NanopicCore", "NanopicAgent"]
        ),
    ],
    // 言語モードは Swift 5 のまま（Swift 6 の厳しい並行性チェックにはまだ移らない）
    swiftLanguageModes: [.v5]
)
