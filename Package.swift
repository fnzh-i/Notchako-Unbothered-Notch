// swift-tools-version: 6.0
import PackageDescription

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
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]
        ),
        .testTarget(name: "FluidMotionTests", dependencies: ["FluidMotion"]),
    ],
    swiftLanguageModes: [.v5]
)
