// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RelaySentinel",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "RelaySentinel", targets: ["RelaySentinel"])
    ],
    targets: [
        .executableTarget(
            name: "RelaySentinel",
            path: "Sources/RelaySentinel"
        )
    ]
)