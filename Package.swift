// swift-tools-version: 6.2
import PackageDescription

// Tests only the app-local safety code; no exploit, FFI, UIKit, or iOS device dependency.
let package = Package(
    name: "SwissKnifeAppSafety",
    platforms: [.macOS(.v12), .iOS(.v15)],
    products: [.library(name: "AppSafetyCore", targets: ["AppSafetyCore"])],
    targets: [
        .target(name: "AppSafetyCore", path: "Swiss Knife/Core/Safety"),
        .testTarget(name: "AppSafetyCoreTests", dependencies: ["AppSafetyCore"], path: "Tests/Safety")
    ],
    swiftLanguageModes: [.v5]
)
