import AppKit
import MachO

enum AppInfo {
    static let name = "Notchalant"
    static let creator = "Evert Matthew Matias"
    static let email = "fanshi.dev@gmail.com"
    static let github = URL(string: "https://github.com/fnzh-i/Notchalant")!
    /// The free GitHub version, which can also show music playing in browsers.
    static let githubDownload = URL(string: "https://github.com/fnzh-i/Notchalant/releases/latest")!

    /// The logo, built into the app binary itself so it shows up whether the
    /// app runs as Notchalant.app or straight from the terminal.
    static let logo: NSImage? = {
        var size: UInt = 0
        let header = UnsafeRawPointer(#dsohandle).assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(header, "__TEXT", "__logo", &size), size > 0 else { return nil }
        return NSImage(data: Data(bytes: bytes, count: Int(size)))
    }()

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }
}
