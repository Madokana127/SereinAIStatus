// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SereinAIStatus",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SereinAIStatus", targets: ["SereinAIStatus"])
    ],
    targets: [
        .executableTarget(
            name: "SereinAIStatus",
            path: "Sources/SereinAIStatus"
        ),
        .testTarget(
            name: "SereinAIStatusTests",
            dependencies: ["SereinAIStatus"],
            path: "Tests/SereinAIStatusTests"
        )
    ]
)
