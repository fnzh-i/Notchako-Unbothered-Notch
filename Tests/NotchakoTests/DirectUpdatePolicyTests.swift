#if DIRECT_DISTRIBUTION
import Foundation
import Testing
@testable import Notchako

@Suite struct DirectUpdatePolicyTests {
    private let version = "1.2.0"
    private let release = URL(string: "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v1.2.0/Notchako-Direct-1.2.0.zip")!

    private func permits(version: String = "1.2.0", installedVersion: String = "1.1.1", build: String = "8", installed: String = "7",
                         url: URL? = nil, bytes: UInt64 = 100, type: String = "application",
                         signature: Bool = true) -> Bool {
        DirectUpdatePolicy.permitsUpdate(displayVersion: version, installedVersion: installedVersion, build: build, installedBuild: installed,
                                          url: url ?? release, bytes: bytes, installationType: type,
                                          feedSignatureVerified: signature)
    }

    @Test func acceptsOnlyNewerApprovedStableDirectArchive() {
        #expect(permits())
        for build in ["7", "6", "0", "-1", "08", "8.0", "8b"] { #expect(!permits(build: build)) }
        for version in ["1.2", "1.2.0-beta.1", "1.02.0", "../1.2.0"] { #expect(!permits(version: version)) }
        #expect(!permits(installedVersion: "1.2.0"))
        #expect(!permits(installedVersion: "1.3.0"))
        #expect(permits(installedVersion: "1.1.99"))
        #expect(!permits(signature: false))
        #expect(!permits(type: "package"))
        #expect(!permits(bytes: 0))
        #expect(!permits(bytes: DirectUpdatePolicy.maxArchiveBytes + 1))
    }

    @Test func rejectsMutableAndOtherProductURLs() {
        for url in [
            "http://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v1.2.0/Notchako-Direct-1.2.0.zip",
            "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/latest/download/Notchako-Direct-1.2.0.zip",
            "https://github.com/fnzh-i/Notchako-Extensions/releases/download/v1.2.0/Notchako-Direct-1.2.0.zip",
            "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v1.2.0/Notchako-Direct-1.2.0.zip?alternate=1",
            "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/download/v1.2.0/Notchako-Direct-1.2.0.pkg"
        ] { #expect(!permits(url: URL(string: url)!)) }
    }

    @Test func malformedAndZeroPublicKeysAreRejected() {
        #expect(!DirectUpdatePolicy.publicKeyIsValid(""))
        #expect(!DirectUpdatePolicy.publicKeyIsValid("placeholder"))
        #expect(!DirectUpdatePolicy.publicKeyIsValid(Data(repeating: 0, count: 32).base64EncodedString()))
        #expect(!DirectUpdatePolicy.publicKeyIsValid(Data(repeating: 1, count: 31).base64EncodedString()))
        #expect(!DirectUpdatePolicy.configurationIsValid([:]))
    }
}
#endif
