// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LampCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "LampCore", targets: ["LampCore"])],
    targets: [
        .target(name: "LampCore", path: "boringNotch/Lamp/Core"),
        .testTarget(
            name: "LampCoreTests",
            dependencies: ["LampCore"],
            path: "LampTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
