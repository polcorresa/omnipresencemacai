// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OmniPresence",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "OmniPresence", targets: ["OmniPresence"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.2.0"),
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", from: "2.4.0"),
    ],
    targets: [
        // Foundation-only logic: models, config, logging, providers. Unit-testable.
        .target(
            name: "OmniCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // AppKit/SwiftUI app: menu bar, panels, capture, settings.
        .executableTarget(
            name: "OmniPresence",
            dependencies: [
                "OmniCore",
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "OmniCoreTests",
            dependencies: ["OmniCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
