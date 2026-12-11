// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Info.plist is embedded into the binary so macOS knows the app's name and
// why it asks for the camera, even when run straight from the terminal.
let infoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Support/Info.plist").path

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
                                           "-Xlinker", "__info_plist", "-Xlinker", infoPlist])]
        ),
        .testTarget(name: "FluidMotionTests", dependencies: ["FluidMotion"]),
        .testTarget(name: "NotchalantTests", dependencies: ["Notchalant"]),
    ],
    swiftLanguageModes: [.v5]
)
