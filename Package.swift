// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Command Line Tools ship the Swift Testing macro plugin but `swift test` doesn't load it (CLT-only
// toolchain bug). Load it explicitly when it's there; Xcode toolchains don't need this.
let testingMacros = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingMacros)
    ? [.unsafeFlags(["-load-plugin-library", testingMacros])] : []

var targets: [Target] = [
    // Platform-free logic: wheel contents, geometry, output naming, never-overwrite placement,
    // temp-folder-then-move. Foundation only.
    .target(name: "TouchWheelCore"),
    .testTarget(name: "TouchWheelCoreTests", dependencies: ["TouchWheelCore"], swiftSettings: testSettings),
    // macOS media work (ImageIO, AVFoundation, PDFKit, Vision) on top of the core; re-exports it.
    .target(name: "TouchWheelKit", dependencies: ["TouchWheelCore", "CWebP"]),
    // libwebp 1.5.0 (BSD), vendored as source: ImageIO can read WebP but can't write it.
    .target(
        name: "CWebP",
        path: "Vendor/libwebp",
        exclude: ["COPYING", "PATENTS"],
        sources: ["src/dec", "src/dsp", "src/enc", "src/utils", "sharpyuv"],
        publicHeadersPath: "src/webp",
        cSettings: [.headerSearchPath(".")]
    ),
    .executableTarget(
        name: "TouchWheel",
        dependencies: ["TouchWheelKit"],
        swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
    .testTarget(name: "TouchWheelKitTests", dependencies: ["TouchWheelKit"], swiftSettings: testSettings),
]

let package = Package(name: "TouchWheel", platforms: [.macOS(.v14)], targets: targets)
