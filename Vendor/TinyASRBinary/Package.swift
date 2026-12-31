// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TinyASRBinary",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "TinyASR", targets: ["TinyASR"])
    ],
    targets: [
        .binaryTarget(
            name: "TinyASR",
            path: "TinyASR.xcframework"
        )
    ]
)
