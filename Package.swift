// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DevSpace",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DevSpace", targets: ["DevSpace"])],
    targets: [
        .target(name: "DevSpaceCore"),
        .executableTarget(name: "DevSpace", dependencies: ["DevSpaceCore"]),
        .testTarget(name: "DevSpaceCoreTests", dependencies: ["DevSpaceCore"])
    ]
)
