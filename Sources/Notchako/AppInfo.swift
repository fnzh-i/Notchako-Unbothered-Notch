import AppKit
import MachO

enum AppInfo {
    /// Full name, shown on the About page and by macOS (permission prompts, Login Items).
    static let name = "Notchako: Unbothered Notch"
    /// Short name for running text and tight spaces (also the .app file name).
    static let shortName = "Notchako"
    static let creator = "Evert Matthew Matias"
    static let email = "fanshi.dev@gmail.com"
    static let github = URL(string: "https://github.com/fnzh-i/Notchako-Unbothered-Notch")!
    /// Official Direct release; browser playback also needs the separate audio companion.
    static let githubDownload = URL(string: "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/latest")!
    static let browserAudioDownload = URL(string: "https://github.com/fnzh-i/Notchako-Extensions/releases/tag/browser-live-audio-v1.0.1")!
    static let privacyPolicy = URL(string: "https://notchako-website.vercel.app/privacy")!

    /// Explain the exact compiled edition without claiming the app never
    /// contacts the network, or describing unshipped companion capabilities.
    static var privacyDescription: String {
        var parts = ["Your shelf, notes, layouts and settings stay on this Mac. No accounts, ads or developer analytics. Camera, calendar and sharing use macOS permissions and controls."]
        #if APPSTORE || DIRECT_DISTRIBUTION
        parts.append("Spotify artwork may be requested over HTTPS when using the Apple Music and Spotify player.")
        #endif
        #if EXTENSION_HOST
        parts.append("Optional companions have separate permissions and share activity data locally.")
        #endif
        #if DIRECT_UPDATER
        parts.append("Update checks contact GitHub when requested or when automatic checks are enabled. System profiling is off.")
        #endif
        return parts.joined(separator: " ")
    }

    /// The logo, built into the app binary itself so it shows up whether the
    /// app runs as Notchako.app or straight from the terminal.
    static let logo: NSImage? = {
        var size: UInt = 0
        let header = UnsafeRawPointer(#dsohandle).assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(header, "__TEXT", "__logo", &size), size > 0 else { return nil }
        return NSImage(data: Data(bytes: bytes, count: Int(size)))
    }()

    static var version: String {
        #if DIRECT_DISTRIBUTION
        let fallback = "1.2.2"
        #else
        let fallback = "1.2.1"
        #endif
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? fallback
    }
}
