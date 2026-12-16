// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LogMac",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LogMac", targets: ["LogMac"]),
    ],
    dependencies: [
        .package(path: "../ios/App/LogNative"),
    ],
    targets: [
        .executableTarget(
            name: "LogMac",
            dependencies: [
                .product(name: "LogMacKit", package: "LogNative"),
            ]
        ),
    ]
)
