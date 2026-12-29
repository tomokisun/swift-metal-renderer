// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MetalRenderer",
    platforms: [.macOS(.v27), .iOS(.v27)],
    products: [
        .library(name: "RigidDynamics", targets: ["RigidDynamics"]),
        .library(name: "MetalRenderer", targets: ["MetalRenderer"]),
        .library(name: "LandscapeScenes", targets: ["LandscapeScenes"]),
        .executable(name: "render", targets: ["RenderCLI"]),
    ],
    targets: [
        .target(name: "RigidDynamics"),
        .target(name: "MetalRenderer", resources: [.process("Shaders")]),
        .target(
            name: "LandscapeScenes", dependencies: ["MetalRenderer", "RigidDynamics"],
            resources: [.copy("Surfaces")]),
        .executableTarget(name: "RenderCLI", dependencies: ["MetalRenderer", "LandscapeScenes"]),
        .executableTarget(name: "CloudTrainer", dependencies: ["MetalRenderer"]),
        .executableTarget(name: "LightBench", dependencies: ["MetalRenderer"], path: "Benchmarks/LightBox/Swift"),
        .executableTarget(name: "DynamicsBench", dependencies: ["RigidDynamics"]),
        .testTarget(name: "DynamicsTests", dependencies: ["RigidDynamics"]),
        .testTarget(name: "MetalRendererTests", dependencies: ["MetalRenderer", "LandscapeScenes"]),
    ]
)
