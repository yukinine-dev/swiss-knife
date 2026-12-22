// swift-tools-version: 6.2
import PackageDescription

// Tests only the app-local safety code; no exploit, FFI, UIKit, or iOS device dependency.
let package = Package(
    name: "SwissKnifeAppSafety",
    platforms: [.macOS(.v12), .iOS(.v15)],
    products: [.library(name: "AppSafetyCore", targets: ["AppSafetyCore"])],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation", exact: "0.9.20"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1")
    ],
    targets: [
        .target(name: "AppSafetyCore", dependencies: [
            .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))
        ], path: "Swiss Knife/Core/Safety"),
        .testTarget(name: "AppSafetyCoreTests", dependencies: ["AppSafetyCore"], path: "Tests/Safety")
    ],
    swiftLanguageModes: [.v5]
)
