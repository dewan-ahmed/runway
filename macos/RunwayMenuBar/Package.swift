// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RunwayMenuBar",
    platforms: [
        .macOS(.v13),
    ],
    products: [
        .library(name: "RunwaySnapshotCore", targets: ["RunwaySnapshotCore"]),
        .executable(name: "RunwayMenuBar", targets: ["RunwayMenuBar"]),
    ],
    targets: [
        .target(
            name: "RunwaySnapshotCore",
            path: "Sources/RunwaySnapshotCore"
        ),
        .executableTarget(
            name: "RunwayMenuBar",
            dependencies: ["RunwaySnapshotCore"],
            path: "Sources/RunwayMenuBar"
        ),
        .testTarget(
            name: "RunwaySnapshotCoreTests",
            dependencies: ["RunwaySnapshotCore"],
            path: "Tests/RunwaySnapshotCoreTests"
        ),
    ]
)
