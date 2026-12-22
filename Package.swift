// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "my-vr",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "GlassesKit"),
        .target(name: "ControlKit", dependencies: ["GlassesKit"]),
        .target(name: "StereoKit"),
        .executableTarget(name: "glasses-probe", dependencies: ["GlassesKit"]),
        .executableTarget(name: "pro2-control", dependencies: ["ControlKit"]),
        .testTarget(name: "GlassesKitTests", dependencies: ["GlassesKit"]),
        .testTarget(name: "StereoKitTests", dependencies: ["StereoKit"]),
        .target(name: "AssistKit", dependencies: ["GlassesKit"]),
        .executableTarget(name: "vr-assist", dependencies: ["AssistKit"]),
        .testTarget(name: "AssistKitTests", dependencies: ["AssistKit"]),
        .target(name: "PlayerKit", dependencies: ["GlassesKit", "StereoKit"]),
        .executableTarget(name: "vr-player", dependencies: ["PlayerKit"]),
        .testTarget(name: "PlayerKitTests", dependencies: ["PlayerKit"]),
        .target(name: "SixDoFKit", dependencies: ["GlassesKit"]),
        .executableTarget(name: "vr-sixdof", dependencies: ["SixDoFKit"]),
        .testTarget(name: "SixDoFKitTests", dependencies: ["SixDoFKit"]),
        .target(name: "DeskKit", dependencies: ["GlassesKit", "StereoKit", "SixDoFKit"]),
        .executableTarget(name: "vr-desk", dependencies: ["DeskKit"]),
        .testTarget(name: "DeskKitTests", dependencies: ["DeskKit"]),
    ]
)
