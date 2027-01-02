// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Info.plist is embedded into the binary so macOS knows the app's name and
// why it asks for the camera, even when run straight from the terminal.
let support = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Support")
let configuration = support.deletingLastPathComponent().appendingPathComponent("Configuration")
let environment = ProcessInfo.processInfo.environment

// The edition is chosen when the package is loaded, so code that does not
// belong to an edition is never compiled or linked into it:
//   (no variable)                                             the GitHub build, used by scripts/bundle.sh
//   NOTCHAKO_EDITION=appstore                                 the Mac App Store app as shipped
//   NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1  the App Store app that talks to companion extensions
//   NOTCHAKO_EDITION=direct                                   the Direct edition, which talks to companion extensions
let edition = environment["NOTCHAKO_EDITION"] ?? "legacy"
precondition(["legacy", "appstore", "direct"].contains(edition), "Unknown NOTCHAKO_EDITION")
let direct = edition == "direct"
let appStore = edition == "appstore"
let companionsSwitch = environment["NOTCHAKO_APPSTORE_COMPANIONS"] ?? ""
precondition(["", "0", "1"].contains(companionsSwitch), "NOTCHAKO_APPSTORE_COMPANIONS must be 1 or unset")
let appStoreCompanions = companionsSwitch == "1"
precondition(!appStoreCompanions || appStore,
             "NOTCHAKO_APPSTORE_COMPANIONS=1 only works together with NOTCHAKO_EDITION=appstore")
// An extension host draws what companion apps report. It has no audio tap,
// no MediaRemote adapter and no face recognition of its own.
let extensionHost = direct || appStoreCompanions
// Experimental extensions are never listed in an App Store build, so only
// Direct knows NotchWho (its mascot, client and contract).
let notchWhoExtension = direct

// A signed Direct updater is opt-in at packaging time. No Sparkle target or
// update-feed configuration exists in the legacy and App Store graphs.
let directUpdaterPlist = direct ? environment["NOTCHAKO_DIRECT_UPDATER_INFO_PLIST"].flatMap { $0.isEmpty ? nil : $0 } : nil
let directUpdater = directUpdaterPlist != nil
if let path = directUpdaterPlist {
    precondition(path.hasPrefix("/") && FileManager.default.fileExists(atPath: path),
                 "Direct updater requires an absolute, prepared Info.plist")
}
let updateTargets: [Target] = directUpdater ? [
    .binaryTarget(name: "Sparkle",
                  url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
                  checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15")
] : []
let updateProducts: [Target.Dependency] = directUpdater ? [.target(name: "Sparkle")] : []
let updateLinkerSettings: [LinkerSetting] = directUpdater ? [
    .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
] : []

let infoPlist = direct
    ? (directUpdaterPlist ?? configuration.appendingPathComponent("Direct-Info.plist").path)
    : appStoreCompanions
        ? configuration.appendingPathComponent("AppStore-Companions-Info.plist").path
        : support.appendingPathComponent("Info.plist").path
let editionSettings: [SwiftSetting] =
    (appStore ? [.define("APPSTORE"), .define("APP_STORE")] : direct ? [.define("DIRECT_DISTRIBUTION")] : [])
    + (extensionHost ? [.define("EXTENSION_HOST")] : [])
    + (notchWhoExtension ? [.define("NOTCHWHO_EXTENSION")] : [])
    + (directUpdater ? [.define("DIRECT_UPDATER")] : [])
let markers = configuration.appendingPathComponent("BuildMarkers")
let editionMarker = markers.appendingPathComponent((appStoreCompanions ? "appstore-companions" : edition) + ".txt").path
let logo = support.appendingPathComponent("Logo-256.png").path
let popHover = support.appendingPathComponent("Sounds/pop-hover.wav").path
let popPress = support.appendingPathComponent("Sounds/pop-press.wav").path
let tako = support.appendingPathComponent("Notako/tako-peeking.svg").path

// Only extension hosts depend on the shared SDK. Default to the exact
// compatible revision used for the verified Direct 1.2.2 release, not the
// changing sibling checkout. Explicit local paths are development-only;
// compatible source and the edition's tests remain required for any override.
let kitDefaultURL = "https://github.com/fnzh-i/Notchako-Extensions.git"
let kitDefaultRevision = "c4f044518268cef392fada0f763744e52a8ef535"
var kitDependencies: [Package.Dependency] = []
var kitProducts: [Target.Dependency] = []
if extensionHost {
    func given(_ name: String) -> String? { environment[name].flatMap { $0.isEmpty ? nil : $0 } }
    let url = given("NOTCHAKO_EXTENSIONKIT_URL")
    let revision = given("NOTCHAKO_EXTENSIONKIT_REVISION")
    let localPath = given("NOTCHAKO_EXTENSIONKIT_PATH")
    precondition((url == nil) == (revision == nil),
                 "Set NOTCHAKO_EXTENSIONKIT_URL and NOTCHAKO_EXTENSIONKIT_REVISION together, or neither")
    precondition(localPath == nil || url == nil,
                 "Choose NOTCHAKO_EXTENSIONKIT_PATH or the remote URL and revision, not both")
    let kitPackage: String
    if let path = localPath {
        let root = support.deletingLastPathComponent()
        let packageURL = URL(fileURLWithPath: path, relativeTo: root).standardizedFileURL
        precondition(FileManager.default.fileExists(atPath: packageURL.appendingPathComponent("Package.swift").path),
                     "Explicit NOTCHAKO_EXTENSIONKIT_PATH must contain a compatible Package.swift")
        kitPackage = packageURL.lastPathComponent
        kitDependencies = [.package(path: packageURL.path)]
    } else {
        let selectedURL = url ?? kitDefaultURL
        let selectedRevision = revision ?? kitDefaultRevision
        precondition(selectedURL == kitDefaultURL,
                     "Remote NotchakoExtensionKit must use the canonical GitHub repository")
        precondition(selectedRevision.utf8.count == 40 && selectedRevision.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }, "NOTCHAKO_EXTENSIONKIT_REVISION must be a full 40-character commit SHA")
        kitPackage = "Notchako-Extensions"
        kitDependencies = [.package(url: selectedURL, revision: selectedRevision.lowercased())]
    }
    // The runtime finds, checks and talks to companions. NotchWho's contract
    // is linked only where NotchWho is approved (Direct).
    kitProducts = (["NotchakoExtensionKit", "NotchakoExtensionRuntime", "BrowserLiveAudioContract"]
        + (notchWhoExtension ? ["NotchWhoContract"] : []))
        .map { .product(name: $0, package: kitPackage) }
}

// Target membership keeps the editions apart: a file left out here cannot end
// up in that edition's binary. Paths are relative to Sources/Notchako.
let extensionHostOnly = ["ExtensionHost", "UI/ExtensionActivities", "Settings/Extensions"]
let notchWhoOnly = ["ExtensionHost/NotchWho", "UI/ExtensionActivities/NotchWho"]
let builtInOnly = ["AudioLevelTap.swift", "NowPlayingAdapter.swift"]
let updaterSources = direct ? [] : ["Update"]

let package = Package(
    name: "Notchako",
    platforms: [.macOS(.v15)],
    products: [
        // Reusable motion system: can be dropped into any SwiftUI app.
        .library(name: "FluidMotion", targets: ["FluidMotion"]),
    ],
    dependencies: kitDependencies,
    targets: [
        .target(name: "FluidMotion"),
        .executableTarget(
            name: "Notchako",
            dependencies: ["FluidMotion"] + kitProducts + updateProducts,
            exclude: (extensionHost ? builtInOnly + (notchWhoExtension ? [] : notchWhoOnly) : extensionHostOnly) + updaterSources,
            swiftSettings: editionSettings + [.unsafeFlags(["-Osize"], .when(configuration: .release))],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__info_plist", "-Xlinker", infoPlist,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__notch_edition", "-Xlinker", editionMarker,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__logo", "-Xlinker", logo,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__pop_hover", "-Xlinker", popHover,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__pop_press", "-Xlinker", popPress,
                                           "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__tako", "-Xlinker", tako]),
                             .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__notch_build", "-Xlinker",
                                           markers.appendingPathComponent("release.txt").path], .when(configuration: .release)),
                             .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT",
                                           "-Xlinker", "__notch_build", "-Xlinker",
                                           markers.appendingPathComponent("debug.txt").path], .when(configuration: .debug))] + updateLinkerSettings
        ),
        .testTarget(name: "FluidMotionTests", dependencies: ["FluidMotion"]),
        .testTarget(name: "NotchakoTests", dependencies: ["Notchako"] + kitProducts + updateProducts, swiftSettings: editionSettings),
    ] + updateTargets,
    swiftLanguageModes: [.v5]
)
