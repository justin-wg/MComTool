// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MComTool",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "MComTool", targets: ["MComTool"]), .library(name: "MComCore", targets: ["MComCore"])],
    targets: [
        .target(name: "MComCore"),
        .executableTarget(name: "MComTool", dependencies: ["MComCore"]),
        .testTarget(name: "MComCoreTests", dependencies: ["MComCore"])
    ]
)
