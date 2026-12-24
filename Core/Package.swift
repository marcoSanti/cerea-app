// swift-tools-version:5.10
import PackageDescription

// What every Cerea app shares and that needs no Apple framework, so its tests run on Linux too.
let package = Package(
    name: "CereaCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "CereaCore", targets: ["CereaCore"])],
    targets: [
        .target(name: "CereaCore"),
        .testTarget(name: "CereaCoreTests", dependencies: ["CereaCore"], exclude: ["Fixtures"]),
    ]
)
