import Testing
@testable import Notchako

@Suite struct PrivacyDisclosureTests {
    @Test func privacyLinkIsExactAndDisclosureMatchesEdition() {
        #expect(AppInfo.privacyPolicy.absoluteString == "https://notchako-website.vercel.app/privacy")
        let description = AppInfo.privacyDescription
        #expect(description.contains("No accounts, ads or developer analytics"))
        #expect(!description.contains("ever collected or sent anywhere"))
        #if APPSTORE || DIRECT_DISTRIBUTION
        #expect(description.contains("Spotify artwork"))
        #expect(description.contains("HTTPS"))
        #else
        #expect(!description.contains("Spotify artwork"))
        #endif
        #if EXTENSION_HOST
        #expect(description.contains("separate permissions"))
        #else
        #expect(!description.contains("companions"))
        #endif
        #if DIRECT_UPDATER
        #expect(description.contains("Update checks contact GitHub"))
        #expect(description.contains("System profiling is off"))
        #else
        #expect(!description.contains("Update checks"))
        #endif
    }

    @Test func helpLinksSeparateDirectAndAudioCompanion() {
        #expect(AppInfo.githubDownload.absoluteString == "https://github.com/fnzh-i/Notchako-Unbothered-Notch/releases/latest")
        #expect(AppInfo.browserAudioDownload.absoluteString == "https://github.com/fnzh-i/Notchako-Extensions/releases/tag/browser-live-audio-v1.0.1")
    }
}
