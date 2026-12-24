// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SwissKnifeSafePreview",
    platforms: [.macOS(.v12), .iOS(.v16)],
    products: [.library(name: "SafePreviewCore", targets: ["SafePreviewCore"])],
    targets: [
        .target(name: "SafePreviewCore", path: "Sources/Core"),
        .testTarget(name: "SafePreviewCoreTests", dependencies: ["SafePreviewCore"], path: "Tests")
    ],
    swiftLanguageModes: [.v5]
)
