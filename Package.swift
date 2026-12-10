// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "DownloadsSorter",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "SorterCore"),
        .executableTarget(name: "DownloadsSorter", dependencies: ["SorterCore"]),
        .testTarget(name: "SorterCoreTests", dependencies: ["SorterCore"]),
    ],
    swiftLanguageModes: [.v5]
)
