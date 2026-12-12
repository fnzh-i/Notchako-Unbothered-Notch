// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Info.plist is embedded into the binary so macOS knows the app's name and
// why it asks for the camera, even when run straight from the terminal.
let support = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Support")
// Opt-in graph isolation: App Store builds never declare or link NotchWho.
// Keep the historical no-environment build for scripts/bundle.sh.
let edition = ProcessInfo.processInfo.environment["NOTCHAKO_EDITION"] ?? "legacy"
precondition(["legacy", "appstore", "direct"].contains(edition), "Unknown NOTCHAKO_EDITION")
let direct = edition == "direct"
let infoPlist = direct
    ? support.deletingLastPathComponent().appendingPathComponent("Configuration/Direct-Info.plist").path
    : support.appendingPathComponent("Info.plist").path
let editionSettings: [SwiftSetting] = edition == "appstore"
    ? [.define("APPSTORE"), .define("APP_STORE")]
    : direct ? [.define("DIRECT_DISTRIBUTION")] : []
let logo = support.appendingPathComponent("Logo-256.png").path
let popHover = support.appendingPathComponent("Sounds/pop-hover.wav").path
let popPress = support.appendingPathComponent("Sounds/pop-press.wav").path
let tako = support.appendingPathComponent("Notako/tako-peeking.svg").path

let package = Package(
    name: "Notchako",
    platforms: [.macOS(.v15)],
    products: [
        // Reusable motion system: can be dropped into any SwiftUI app.
        .library(name: "FluidMotion", targets: ["FluidMotion"]),
    ],
    targets: [
        .target(name: "FluidMotion"),
        .executableTarget(
            name: "Notchako",
            dependencies: direct ? ["FluidMotion", "NotchWho"] : ["FluidMotion"],
            swiftSettings: editionSettings + [.unsafeFlags(["-Osize"], .when(configuration: .release))],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__info_plist", "-Xlinker", infoPlist,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__logo", "-Xlinker", logo,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__pop_hover", "-Xlinker", popHover,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__pop_press", "-Xlinker", popPress,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__tako", "-Xlinker", tako])]
        ),
        .testTarget(name: "FluidMotionTests", dependencies: ["FluidMotion"]),
        .testTarget(name: "NotchakoTests", dependencies: ["Notchako"], swiftSettings: editionSettings),
    ] + (direct ? [
        .target(name: "NotchWho", swiftSettings: [.define("DIRECT_DISTRIBUTION")]),
        .testTarget(name: "NotchWhoTests", dependencies: ["NotchWho"]),
    ] : []),
    swiftLanguageModes: [.v5]
)
