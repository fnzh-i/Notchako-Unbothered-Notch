import Foundation

enum AppInfo {
    static let name = "Notchalant"
    static let creator = "Evert Matthew Matias"
    static let email = "fanshi.dev@gmail.com"
    static let github = URL(string: "https://github.com/fnzh-i/Notchalant")!

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }
}
