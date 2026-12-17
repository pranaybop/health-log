// swift-tools-version: 5.10
import PackageDescription

// The Xcode project links the "LogNative" product; every .swift file under Sources/ is compiled
// automatically, so adding a file never touches the project file.
//
//   LogCore    data models, Supabase calls, dates, core calculations, the shared store
//   LogUI      SwiftUI screens (Shared/, Today/, Meds/, Log/, Trends/); places LogHealth's HealthSyncPanel
//   LogHealth  Apple Health sync in Swift, with background refresh, and its status panel
//   LogWhoop   WHOOP 5.0 / MG BLE live heart rate, R-R HRV, battery, and Supabase sync
//   LogActivity  the hunger Live Activity's shared types and its log buttons (also linked by the
//              LogWidgets extension, which draws it on the Lock Screen and in the Dynamic Island)
let package = Package(
    name: "LogNative",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LogNative", targets: ["LogCore", "LogUI", "LogHealth", "LogWhoop", "WhoopRS", "LogActivity"]),
        .library(name: "LogMacKit", targets: ["LogCore", "LogUI", "LogHealth", "LogWhoop", "LogActivity"]),
        .library(name: "LogActivity", targets: ["LogActivity", "LogCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Rudra5417/whoop5-protocol.git", revision: "769b8c3707e426c55516cd90a790bf0bb6dffb95"),
        .package(url: "https://github.com/Asherlc/whoop-ble-swift.git", exact: "0.1.44"),
    ],
    targets: [
        .binaryTarget(name: "WhoopFFI", path: "Frameworks/WhoopFFI.xcframework"),
        .target(name: "WhoopRS", dependencies: [
            .target(name: "WhoopFFI", condition: .when(platforms: [.iOS])),
        ]),
        .target(name: "LogCore"),
        .target(name: "LogUI", dependencies: ["LogCore", "LogHealth", "LogWhoop", "LogActivity"],
                linkerSettings: [.linkedFramework("UserNotifications")]),
        .target(name: "LogActivity", dependencies: ["LogCore"], linkerSettings: [
            .linkedFramework("ActivityKit", .when(platforms: [.iOS])),
            .linkedFramework("AppIntents"),
        ]),
        .target(name: "LogHealth", dependencies: ["LogCore"], linkerSettings: [
            .linkedFramework("HealthKit", .when(platforms: [.iOS])),
        ]),
        .target(name: "LogWhoop", dependencies: [
            "LogCore",
            .target(name: "WhoopRS", condition: .when(platforms: [.iOS])),
            .product(name: "Whoop5Protocol", package: "whoop5-protocol", condition: .when(platforms: [.iOS])),
            .product(name: "WhoopBLE", package: "whoop-ble-swift", condition: .when(platforms: [.iOS])),
        ], linkerSettings: [
            .linkedFramework("CoreBluetooth", .when(platforms: [.iOS])),
        ]),
        .testTarget(name: "LogCoreTests", dependencies: ["LogCore", "LogUI"], resources: [.copy("Fixtures")]),
        .testTarget(name: "LogHealthTests", dependencies: ["LogHealth", "LogCore"]),
        .testTarget(name: "LogWhoopTests", dependencies: [
            "LogWhoop",
            .target(name: "WhoopRS", condition: .when(platforms: [.iOS])),
            "LogCore",
            .product(name: "Whoop5Protocol", package: "whoop5-protocol", condition: .when(platforms: [.iOS])),
            .product(name: "WhoopBLE", package: "whoop-ble-swift", condition: .when(platforms: [.iOS])),
        ]),
    ]
)
