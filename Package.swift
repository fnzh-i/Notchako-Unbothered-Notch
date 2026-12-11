// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Info.plist is embedded into the binary so macOS knows the app's name and
// why it asks for the camera, even when run straight from the terminal.
let support = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Support")
let infoPlist = support.appendingPathComponent("Info.plist").path
let logo = support.appendingPathComponent("Logo-256.png").path
let popHover = support.appendingPathComponent("Sounds/pop-hover.wav").path
let popPress = support.appendingPathComponent("Sounds/pop-press.wav").path
let tako = support.appendingPathComponent("Notako/tako-peeking.svg").path

let package = Package(
    name: "Notchalant",
    platforms: [.macOS(.v15)],
    products: [
        // Reusable motion system: can be dropped into any SwiftUI app.
        .library(name: "FluidMotion", targets: ["FluidMotion"]),
    ],
    targets: [
        .target(name: "FluidMotion"),
        .executableTarget(
            name: "Notchalant",
            dependencies: ["FluidMotion"],
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))],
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
        .testTarget(name: "NotchalantTests", dependencies: ["Notchalant"]),
    ],
    swiftLanguageModes: [.v5]
)
