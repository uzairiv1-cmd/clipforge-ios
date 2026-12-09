// swift-tools-version:5.9
// The app's video-independent logic, so it can be unit tested with `swift test`.
import PackageDescription

let package = Package(
    name: "ClipCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "ClipCore", targets: ["ClipCore"])],
    targets: [
        .target(name: "ClipCore", path: "Core"),
        .testTarget(name: "ClipCoreTests", dependencies: ["ClipCore"], path: "Tests/ClipCoreTests"),
    ]
)
