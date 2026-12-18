// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SkyAgent",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "SkyAgent", targets: ["SkyAgent"])
    ],
    targets: [
        .executableTarget(
            name: "SkyAgent",
            path: "Sources/SkyAgent",
            resources: [
                .copy("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Speech")
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
