// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Everywhere",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Everywhere", targets: ["Everywhere"]),
        .library(name: "EverywhereCore", targets: ["EverywhereCore"]),
    ],
    targets: [
        .target(name: "EverywhereCore"),
        .executableTarget(name: "Everywhere", dependencies: ["EverywhereCore"]),
        .testTarget(name: "EverywhereCoreTests", dependencies: ["EverywhereCore"]),
    ]
)
