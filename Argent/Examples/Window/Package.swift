// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "RainWindow",
    platforms: [.macOS(.v27), .iOS(.v27)],
    dependencies: [.package(name: "LocalArgent", path: "../..")],
    targets: [
        .executableTarget(
            name: "RainWindow",
            dependencies: [
                .product(name: "RainScene", package: "LocalArgent"),
                .product(name: "Argent", package: "LocalArgent"),
            ])
    ])
