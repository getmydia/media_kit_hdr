// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// libmpv is not a dependency: `MpvApi.swift` resolves its symbols at runtime
// from the `Mpv.framework` that media_kit_hdr_libs_macos or
// media_kit_hdr_libs_ios embeds.
let package = Package(
    name: "media_kit_hdr",
    platforms: [
        .iOS("15.0"),
        .macOS("12.0")
    ],
    products: [
        .library(name: "media-kit-hdr", targets: ["media_kit_hdr"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        .target(
            name: "media_kit_hdr",
            dependencies: [
                .product(name: "FlutterFramework", package: "FlutterFramework")
            ]
        )
    ]
)
