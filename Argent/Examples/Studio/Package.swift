// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MyStudio",
    platforms: [.macOS(.v27)],
    dependencies: [.package(name: "LocalArgent", path: "../..")],
    targets: [.executableTarget(name: "MyStudio", dependencies: [.product(name: "Argent", package: "LocalArgent")])]
)
