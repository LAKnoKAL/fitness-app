// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TrackerKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TrackerDomain", targets: ["TrackerDomain"]),
        .library(name: "TrackerStore", targets: ["TrackerStore"]),
        .library(name: "TrackerInbox", targets: ["TrackerInbox"]),
        .library(name: "TrackerAdapters", targets: ["TrackerAdapters"]),
    ],
    targets: [
        // Pure Swift + Foundation. No Apple UI, Health, Vision or notification types.
        .target(name: "TrackerDomain", resources: [.process("Resources")]),
        // SwiftData persistence behind the domain's RecordBackend protocol.
        .target(name: "TrackerStore", dependencies: ["TrackerDomain"]),
        // Files handed from the Share extension to the app. Small, so the extension stays light.
        .target(name: "TrackerInbox", dependencies: ["TrackerDomain"]),
        // Vision, HealthKit, UserNotifications, Keychain and network behind domain protocols.
        .target(name: "TrackerAdapters", dependencies: ["TrackerDomain"]),
        .testTarget(
            name: "TrackerDomainTests", dependencies: ["TrackerDomain"], resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "TrackerStoreTests", dependencies: ["TrackerStore", "TrackerDomain"]),
        .testTarget(name: "TrackerInboxTests", dependencies: ["TrackerInbox", "TrackerDomain"]),
        .testTarget(name: "TrackerAdaptersTests", dependencies: ["TrackerAdapters", "TrackerDomain"]),
    ]
)
