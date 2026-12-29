// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Glass",
    platforms: [.macOS(.v27)],
    dependencies: [.package(name: "LocalArgent", path: "../..")],
    targets: [
        .executableTarget(
            name: "Glass",
            dependencies: [
                .product(name: "Argent", package: "LocalArgent"),
                .product(name: "Workshop", package: "LocalArgent"),
            ])
    ]
)
