// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SereinBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SereinBar", targets: ["SereinBar"])
    ],
    targets: [
        .executableTarget(
            name: "SereinBar",
            path: "Sources/SereinBar"
        ),
        .testTarget(
            name: "SereinBarTests",
            dependencies: ["SereinBar"],
            path: "Tests/SereinBarTests"
        )
    ]
)
