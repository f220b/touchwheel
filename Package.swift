// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Command Line Tools ship the Swift Testing macro plugin but `swift test` doesn't load it (CLT-only
// toolchain bug). Load it explicitly when it's there; Xcode toolchains don't need this.
let testingMacros = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: testingMacros)
    ? [.unsafeFlags(["-load-plugin-library", testingMacros])] : []

// Built on every platform: the shared core, and the Windows adapter's pure rules (so their tests run on macOS too).
var targets: [Target] = [
    // Platform-free logic shared by macOS and Windows: wheel contents, geometry, output naming,
    // never-overwrite placement, temp-folder-then-move. Foundation only.
    .target(name: "TouchWheelCore"),
    .testTarget(name: "TouchWheelCoreTests", dependencies: ["TouchWheelCore"], swiftSettings: testSettings),
    // Windows front end (Win32/OLE via the toolchain's WinSDK module). Its Win32 files are `#if os(Windows)`.
    // Swift 5 mode: Win32 callbacks are C function pointers over global UI-thread state.
    .target(name: "TouchWheelWin", dependencies: ["TouchWheelCore"], swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedLibrary("ole32", .when(platforms: [.windows]))]),   // RegisterDragDrop
    .testTarget(name: "TouchWheelWinTests", dependencies: ["TouchWheelWin"], swiftSettings: testSettings),
]

#if os(Windows)
targets.append(.executableTarget(name: "TouchWheelWinApp", dependencies: ["TouchWheelWin"],
                                 linkerSettings: [.unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"])]))
#else
targets += [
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
#endif

let package = Package(name: "TouchWheel", platforms: [.macOS(.v14)], targets: targets)
