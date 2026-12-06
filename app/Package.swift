// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "HGDRemote",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .target(
            name: "RemoteCore",
            path: "Sources/RemoteCore"
        ),
        .executableTarget(
            name: "HGDRemote",
            dependencies: ["RemoteCore"],
            path: "Sources/HGDRemote"
        ),
        .testTarget(
            name: "RemoteCoreTests",
            dependencies: ["RemoteCore"],
            path: "Tests/RemoteCoreTests"
        )
    ]
)
