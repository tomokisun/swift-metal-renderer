// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Film",
    platforms: [.macOS(.v27)],
    dependencies: [.package(name: "MetalRenderer", path: "../..")],
    targets: [
        .executableTarget(
            name: "Film",
            dependencies: [
                .product(name: "MetalRenderer", package: "MetalRenderer"),
                .product(name: "LandscapeScenes", package: "MetalRenderer"),
            ])
    ]
)
