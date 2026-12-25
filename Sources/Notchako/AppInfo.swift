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
    /// The free GitHub version, which can also show music playing in browsers.
    static let githubDownload = URL(string: "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/latest")!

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
