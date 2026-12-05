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
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "LogNative", targets: ["LogCore", "LogUI", "LogHealth", "LogWhoop", "WhoopRS", "LogActivity"]),
        .library(name: "LogActivity", targets: ["LogActivity", "LogCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/Rudra5417/whoop5-protocol.git", revision: "769b8c3707e426c55516cd90a790bf0bb6dffb95"),
        .package(url: "https://github.com/Asherlc/whoop-ble-swift.git", exact: "0.1.44"),
    ],
    targets: [
        .binaryTarget(name: "WhoopFFI", path: "Frameworks/WhoopFFI.xcframework"),
        .target(name: "WhoopRS", dependencies: ["WhoopFFI"]),
        .target(name: "LogCore"),
        // FoundationModels (Apple Intelligence, iOS 26) is weak-linked so the app still opens on iOS 17-25.
        .target(name: "LogUI", dependencies: ["LogCore", "LogHealth", "LogWhoop", "LogActivity"],
                linkerSettings: [.linkedFramework("UserNotifications"), .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"])]),
        .target(name: "LogActivity", dependencies: ["LogCore"], linkerSettings: [.linkedFramework("ActivityKit"), .linkedFramework("AppIntents")]),
        .target(name: "LogHealth", dependencies: ["LogCore"], linkerSettings: [.linkedFramework("HealthKit")]),
        .target(name: "LogWhoop", dependencies: [
            "LogCore",
            "WhoopRS",
            .product(name: "Whoop5Protocol", package: "whoop5-protocol"),
            .product(name: "WhoopBLE", package: "whoop-ble-swift"),
        ], linkerSettings: [.linkedFramework("CoreBluetooth")]),
        .testTarget(name: "LogCoreTests", dependencies: ["LogCore", "LogUI"], resources: [.copy("Fixtures")]),
        .testTarget(name: "LogHealthTests", dependencies: ["LogHealth", "LogCore"]),
        .testTarget(name: "LogWhoopTests", dependencies: [
            "LogWhoop",
            "WhoopRS",
            "LogCore",
            .product(name: "Whoop5Protocol", package: "whoop5-protocol"),
            .product(name: "WhoopBLE", package: "whoop-ble-swift"),
        ]),
    ]
)
