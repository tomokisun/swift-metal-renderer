// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Argent",
    platforms: [.macOS(.v27), .iOS(.v27)],
    products: [
        .library(name: "Argent", targets: ["Argent"]),
        .library(name: "Workshop", targets: ["Workshop"]),
        .library(name: "RainScene", targets: ["RainScene"]),
        .executable(name: "argent", targets: ["ArgentCLI"]),
        .executable(name: "argent-lab", targets: ["ArgentLab"]),
        .executable(name: "argent-film", targets: ["ArgentFilm"]),
    ],
    targets: [
        .target(name: "Argent", resources: [.copy("Shaders")]),
        .target(name: "Workshop", dependencies: ["Argent"]),
        .target(name: "RainScene", dependencies: ["Argent"]),
        .executableTarget(name: "ArgentCLI", dependencies: ["Argent", "Workshop"]),
        .executableTarget(name: "ArgentLab", dependencies: ["Argent", "Workshop"]),
        .executableTarget(name: "ArgentFilm", dependencies: ["Argent", "Workshop"]),
        .testTarget(name: "ArgentTests", dependencies: ["Argent", "Workshop"]),
        .testTarget(name: "RainSceneTests", dependencies: ["Argent", "RainScene"]),
    ])
