#if DIRECT_DISTRIBUTION
import Foundation

/// The Direct release channel only. Sparkle handles cryptographic archive validation,
/// extraction, authorization, atomic replacement and relaunch. This policy rejects
/// unrelated channels, package installers, old builds and malformed metadata first.
enum DirectUpdatePolicy {
    static let bundleIdentifier = "dev.fnsh.notchako.direct"
    static let allowedFeeds = [
        "https://raw.githubusercontent.com/fnzh-i/Notchako-Unbothered-Notch/direct-updates/appcast.xml",
        "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/latest/download/appcast.xml",
        "https://fnzh-i.github.io/Notchako-Unbothered-Notch/appcast.xml"
    ]
    static let maxArchiveBytes: UInt64 = 250 * 1024 * 1024

    static func publicKeyIsValid(_ value: String) -> Bool {
        guard let bytes = Data(base64Encoded: value), bytes.count == 32,
              !bytes.allSatisfy({ $0 == 0 }) else { return false }
        return bytes.base64EncodedString() == value
    }

    static func configurationIsValid(_ info: [String: Any]) -> Bool {
        guard info["CFBundleIdentifier"] as? String == bundleIdentifier,
              let feed = info["SUFeedURL"] as? String, allowedFeeds.contains(feed),
              let key = info["SUPublicEDKey"] as? String, publicKeyIsValid(key),
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
              info["SURequireSignedFeed"] as? Bool == true,
              info["SURequireFeedBundleIdentifier"] as? Bool == true,
              info["SUAllowsPackageUpdates"] as? Bool == false,
              info["SUAllowsKeyRotationBeforeExtraction"] as? Bool == false,
              info["SUSignedFeedFailureExpirationInterval"] as? Int == 0,
              info["SUEnableAutomaticChecks"] as? Bool == false,
              info["SUAllowsAutomaticUpdates"] as? Bool == false,
              info["SUAutomaticallyUpdate"] as? Bool == false,
              info["SUEnableSystemProfiling"] as? Bool == false,
              info["SUEnableInstallerLauncherService"] as? Bool == false,
              info["SUEnableDownloaderService"] as? Bool == false else { return false }
        return true
    }

    static func validBuildNumber(_ value: String) -> Int64? {
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              value.first != "0", let number = Int64(value), number > 0 else { return nil }
        return number
    }

    static func validReleaseVersion(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 9 && part.utf8.allSatisfy { (48...57).contains($0) }
                && (part.count == 1 || part.first != "0")
        }
    }

    static func isStrictlyNewerVersion(_ version: String, than installed: String) -> Bool {
        guard validReleaseVersion(version), validReleaseVersion(installed) else { return false }
        let offered = version.split(separator: ".").compactMap { Int($0) }
        let current = installed.split(separator: ".").compactMap { Int($0) }
        return current.lexicographicallyPrecedes(offered)
    }

    static func permitsUpdate(displayVersion: String, installedVersion: String, build: String, installedBuild: String,
                              url: URL?, bytes: UInt64, installationType: String,
                              feedSignatureVerified: Bool) -> Bool {
        guard feedSignatureVerified, installationType == "application",
              isStrictlyNewerVersion(displayVersion, than: installedVersion),
              let offered = validBuildNumber(build), let installed = validBuildNumber(installedBuild),
              offered > installed, bytes > 0, bytes <= maxArchiveBytes else { return false }
        // No generic external URLs, aliases, packages or mutable "latest" download assets.
        let expected = "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v\(displayVersion)/Notchako-Direct-\(displayVersion).zip"
        return url?.absoluteString == expected
    }
}
#endif
