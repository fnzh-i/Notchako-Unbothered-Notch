import Foundation
import Testing
@testable import Notchako
#if DIRECT_DISTRIBUTION
import NotchWho
#endif

@MainActor
@Suite struct EditionTests {
    @Test func storageMatchesEdition() {
        #if DIRECT_DISTRIBUTION
        #expect(EditionStorage.folderName == "Notchako Direct")
        #expect(SettingsTab.allCases.contains(.notchWho))
        #expect(ShelfStore.defaultFolder.path.contains("/Notchako Direct/Shelf"))
        #expect(AirDrop.folder.path.contains("/Notchako Direct/AirDrop"))
        #else
        #expect(EditionStorage.folderName == "Notchako")
        #expect(!SettingsTab.allCases.map(\.rawValue).contains("NotchWho"))
        #endif
    }

    #if DIRECT_DISTRIBUTION
    @Test func simultaneousEditionsRequireExplicitHandoff() {
        #expect(DirectEditionLaunch.conflicts(bundleID: "dev.fnsh.notchako", processID: 10, currentProcessID: 20))
        #expect(DirectEditionLaunch.conflicts(bundleID: "dev.fnsh.notchako.direct", processID: 10, currentProcessID: 20))
        #expect(!DirectEditionLaunch.conflicts(bundleID: "dev.fnsh.notchako.direct", processID: 20, currentProcessID: 20))
        #expect(!DirectEditionLaunch.conflicts(bundleID: "com.apple.finder", processID: 10, currentProcessID: 20))
        #expect(!DirectEditionLaunch.conflicts(bundleID: nil, processID: 10, currentProcessID: 20))
    }

    @Test func untouchedNotchWhoHasNoVisibleActivity() {
        let store = UserDefaults(suiteName: "notchako.tests.edition.\(UUID().uuidString)")!
        let model = NotchModel(prefs: Preferences(store: store))
        #expect(model.notchWho.phase == .idle)
        #expect(!model.notchWho.phase.isActive)
        #expect(model.state == .collapsed)
    }

    private func feedbackModel() -> NotchModel {
        let store = UserDefaults(suiteName: "notchako.tests.feedback.\(UUID().uuidString)")!
        let model = NotchModel(prefs: Preferences(store: store))
        model.notchSize = CGSize(width: 200, height: 32)
        return model
    }

    @Test func activityLeavesHardwareCutoutClearAndIdleClearsOnlyItsOwnPeek() {
        let model = feedbackModel()
        model.notchWhoPhaseChanged(.searching)
        #expect(model.state == .peek)
        #expect(model.peekKind == .notchWho(.searching))
        // Content sits below the notch: the peek is exactly one activity row taller.
        #expect(model.size.height == 32 + NotchWhoActivityView.contentHeight)
        #expect(NotchWhoActivityView.contentHeight > 0)
        let expected = min(NotchModel.maxWidth, max(320, NotchWhoActivityView.contentWidth(for: .searching)))
        #expect(model.size.width == expected)
        #expect(model.size.width <= NotchModel.maxWidth)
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
        let model = feedbackModel()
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
        let model = feedbackModel()
        model.notchWhoPhaseChanged(.verifying)
        model.notchWhoPhaseChanged(.welcome)
        // The controller returning to idle must not cut the result short.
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
        let model = feedbackModel()
        model.notchWhoPhaseChanged(.searching)
        model.showPeek(.lowBattery)      // waits: NotchWho owns the peek
        #expect(model.peekKind == .notchWho(.searching))
        model.notchWhoPhaseChanged(.idle)
        model.showPeek(.lowBattery)
        #expect(model.peekKind == .lowBattery)

        let settings = feedbackModel()
        settings.state = .expanded
        settings.page = .settings
        settings.notchWhoPhaseChanged(.searching)
        #expect(settings.state == .expanded)
        #expect(!settings.notchWhoIsShowing)
    }

    @Test func enrollmentCopyCoversEveryStep() {
        let steps: [EnrollmentStep] = [.notStarted, .authenticating, .requestingCamera, .capturing(nil),
                                       .processing, .verifying, .completed, .failed("x"), .cancelled]
            + LookDirection.allCases.map { .capturing($0) }
        for step in steps { #expect(!NotchWhoEnrollmentView.instruction(for: step).isEmpty) }
        #expect(NotchWhoEnrollmentView.instruction(for: .capturing(.left)) == "Turn slightly left.")
        #expect(NotchWhoEnrollmentView.isInProgress(.capturing(.up)))
        #expect(!NotchWhoEnrollmentView.isInProgress(.completed))
        #expect(Set(MascotExpression.allCases.map(NotchWhoMascotGallery.name)).count == MascotExpression.allCases.count)
        #expect(NotchWhoMascotGallery.successSequence.last == .welcome)
        #expect(NotchWhoCopy.disclaimer == "NotchWho is an experimental, on-device facial recognition feature that uses your Mac's standard camera. It is not equivalent to Apple's Face ID. Recognition reliability may vary depending on lighting, camera quality and environmental conditions.")
    }

    @Test func mirrorReservesCameraBeforeViewStartsCapture() {
        let store = UserDefaults(suiteName: "notchako.tests.lease.\(UUID().uuidString)")!
        let model = NotchModel(prefs: Preferences(store: store))
        #expect(model.notchWho.captureIsAllowed())
        model.setMirrorOpen(true)
        #expect(!model.notchWho.captureIsAllowed())
        model.setMirrorOpen(false)
        model.show(.mirror)
        #expect(!model.notchWho.captureIsAllowed())
        model.show(.home)
        #expect(model.notchWho.captureIsAllowed())
    }
    #endif
}
