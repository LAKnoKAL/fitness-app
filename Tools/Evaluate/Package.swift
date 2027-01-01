// swift-tools-version: 6.0
import PackageDescription

/// Measures how well the app reads photos of labels and menus. No part of the app. See docs/EVALUATION.md.
let package = Package(
    name: "Evaluate",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../Packages/TrackerKit")],
    targets: [
        .executableTarget(name: "evaluate", dependencies: [
            .product(name: "TrackerDomain", package: "TrackerKit"), .product(name: "TrackerInbox", package: "TrackerKit"),
            .product(name: "TrackerAdapters", package: "TrackerKit"),
        ]),
    ]
)
