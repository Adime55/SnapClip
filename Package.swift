// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SnapClip",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SnapClip", targets: ["SnapClip"])
    ],
    targets: [
        .executableTarget(
            name: "SnapClip",
            path: "Sources/SnapClip",
            exclude: ["Resources"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Vision"),
                .linkedFramework("VisionKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "SnapClipTests",
            dependencies: ["SnapClip"],
            path: "Tests/SnapClipTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
