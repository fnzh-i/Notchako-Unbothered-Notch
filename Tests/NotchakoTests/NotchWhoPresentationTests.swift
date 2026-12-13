#if EXTENSION_HOST
import AppKit
import Foundation
import NotchakoExtensionKit
import SwiftUI
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

/// How the notch presents extension activity. Offscreen renders only: no
/// window, no camera, no companion.
@MainActor
@Suite struct NotchWhoPresentationTests {
    private func model(_ host: ExtensionHost? = nil) -> NotchModel {
        makeTestModel(extensions: host ?? makeTestHost().0)
    }

    @Test func extensionsPaneRendersWithNothingInstalled() throws {
        let (host, _, _) = makeTestHost(backend: RecordingBackend())
        host.start()
        #expect(host.statuses.allSatisfy { $0.state == .notInstalled })
        let renderer = ImageRenderer(content: ExtensionsPane(host: host).frame(width: 500).padding().background(.black))
        let image = try #require(renderer.cgImage)
        #expect(image.width >= 500)
        #expect(SettingsTab.extensions.bodyHeight > 0)
    }

    #if NOTCHWHO_EXTENSION
    @Test func untouchedNotchWhoHasNoVisibleActivity() {
        let model = model()
        #expect(model.extensions.notchWho.phase == .idle)
        #expect(model.state == .collapsed)
    }

    @Test func companionPhasesDriveThePeek() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: NotchWhoExtension.identifier)
        backend.connect(NotchWhoExtension.identifier)
        let model = model(host)
        let request = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        backend.emit(request, from: NotchWhoExtension.identifier)
        backend.emit(NotchWhoPhaseEvent(activity: request.id, phase: .searching), from: NotchWhoExtension.identifier)
        #expect(model.state == .peek)
        #expect(model.peekKind == .notchWho(.searching))
        // The companion crashing contracts the notch at once.
        backend.disconnect(NotchWhoExtension.identifier)
        #expect(model.state == .collapsed)
    }

    @Test func activityLeavesHardwareCutoutClearAndIdleClearsOnlyItsOwnPeek() {
        let model = model()
        model.notchWhoPhaseChanged(.searching)
        #expect(model.state == .peek)
        #expect(model.peekKind == .notchWho(.searching))
        // Content sits below the notch: the peek is exactly one activity row taller.
        #expect(model.size.height == 32 + NotchWhoActivityView.contentHeight)
        let expected = min(NotchModel.maxWidth, max(320, NotchWhoActivityView.contentWidth(for: .searching)))
        #expect(model.size.width == expected)
        model.notchWhoPhaseChanged(.idle)
        #expect(model.state == .collapsed)
        model.showPeek(.charging)
        model.notchWhoPhaseChanged(.idle)
        #expect(model.state == .peek)
        #expect(model.peekKind == .charging)
        #expect(model.size.width == 360)
        #expect(model.size.height == 32)
    }

    @Test func rapidPhaseChangesNeverShrinkTheSession() {
        let model = model()
        var widths: [CGFloat] = []
        let phases: [NotchWhoPhase] = [.initializing, .searching, .faceDetected, .livenessChallenge(.left),
                                       .verifying, .poorLighting, .verifying, .recognized, .welcome]
        for phase in phases {
            model.notchWhoPhaseChanged(phase)
            #expect(model.state == .peek)
            #expect(model.size.height == 32 + NotchWhoActivityView.contentHeight)
            widths.append(model.size.width)
        }
        #expect(widths == widths.sorted())
        #expect(widths.allSatisfy { $0 <= NotchModel.maxWidth })
    }

    @Test func resultsHoldThenContractWhileCancellationContractsAtOnce() {
        let model = model()
        model.notchWhoPhaseChanged(.verifying)
        model.notchWhoPhaseChanged(.welcome)
        // The companion returning to idle must not cut the result short.
        model.notchWhoPhaseChanged(.idle)
        #expect(model.state == .peek)
        #expect(model.peekKind == .notchWho(.welcome))
        model.endNotchWhoPeek()     // what the hold timer does
        #expect(model.state == .collapsed)
        #expect(!model.notchWhoIsShowing)

        model.notchWhoPhaseChanged(.searching)
        model.notchWhoPhaseChanged(.idle)   // cancelled mid-session
        #expect(model.state == .collapsed)
    }

    @Test func liveSessionKeepsThePeekAndSettingsHidesIt() {
        let model = model()
        model.notchWhoPhaseChanged(.searching)
        model.showPeek(.lowBattery)      // waits: NotchWho owns the peek
        #expect(model.peekKind == .notchWho(.searching))
        model.notchWhoPhaseChanged(.idle)
        model.showPeek(.lowBattery)
        #expect(model.peekKind == .lowBattery)

        let settings = self.model()
        settings.state = .expanded
        settings.page = .settings
        settings.notchWhoPhaseChanged(.searching)
        #expect(settings.state == .expanded)
        #expect(!settings.notchWhoIsShowing)
    }

    @Test func peekRendersForEveryKindOfPhase() throws {
        let model = model()
        model.isSnapshot = true
        for phase in [NotchWhoPhase.searching, .livenessChallenge(.left), .welcome, .authenticationFallback] {
            model.notchWhoPhaseChanged(phase)
            let renderer = ImageRenderer(content: NotchView(model: model).frame(width: 760, height: 140).background(.gray))
            let image = try #require(renderer.cgImage)
            #expect(image.width == 760)
        }
        model.endNotchWhoPeek()
        #expect(model.camera.status == .idle)
    }
    #endif
}
#endif
