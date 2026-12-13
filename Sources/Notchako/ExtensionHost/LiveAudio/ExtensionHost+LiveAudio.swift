import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit

extension ExtensionHost {
    /// The companion is capturing system audio for the bars right now.
    var liveAudioIsCapturing: Bool {
        guard let status = status(of: BrowserLiveAudioExtension.identifier) else { return false }
        return liveAudio.isConnected && liveAudio.captureWanted && status.lifecycle.link == .connected
            && status.lifecycle.report == .active
    }

    #if DIRECT_DISTRIBUTION
    /// Bundle identifier of the app the companion says is playing (for example Safari).
    var liveAudioPlayingApplication: String? { liveAudio.playingApplication }
    #endif
}
