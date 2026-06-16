// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "TmallTitleGenerator",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "TmallTitleGeneratorCore",
            targets: ["TmallTitleGeneratorCore"]
        ),
        .executable(
            name: "TmallTitleGenerator",
            targets: ["TmallTitleGenerator"]
        ),
    ],
    targets: [
        .target(
            name: "TmallTitleGeneratorCore"
        ),
        .executableTarget(
            name: "TmallTitleGenerator",
            dependencies: ["TmallTitleGeneratorCore"]
        ),
        .testTarget(
            name: "TmallTitleGeneratorCoreTests",
            dependencies: ["TmallTitleGeneratorCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
