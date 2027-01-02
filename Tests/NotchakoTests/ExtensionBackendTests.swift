#if EXTENSION_HOST
import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

/// The real backend with fakes for Launch Services, NSWorkspace, the clock and
/// the companion (the kit's own server over the in-memory transport).
@MainActor
@Suite(.serialized) struct ExtensionBackendTests {
    private let audio = BrowserLiveAudioExtension.descriptor
    private let audioCommands: Set<String> = [AudioCaptureCommand.topic, NowPlayingSubscription.topic, PlaybackCommand.topic]

    /// Browser Live Audio installed, turned on, with nothing wanted yet.
    private func audioHarness(status: ExtensionStatusReport = ExtensionStatusReport(state: .ready),
                              manifest: ExtensionManifest? = nil,
                              expecting state: ExtensionLifecycleState = .ready) async throws -> (BackendHarness, FakeCompanion) {
        let harness = try BackendHarness()
        let companion = try harness.install(audio, manifest: manifest, status: status, commandTopics: audioCommands)
        harness.host.start()
        harness.host.setEnabled(true, for: audio.id)
        #expect(await eventually { harness.state(audio.id) == state })
        return (harness, companion)
    }

    // MARK: Zero cost

    @Test func nothingInstalledCostsNothing() async throws {
        let harness = try BackendHarness()
        ExtensionPreferenceStore(defaults: harness.defaults).set(.enabled, for: audio.id)
        let host = ExtensionHost(backend: harness.backend, preferences: ExtensionPreferenceStore(defaults: harness.defaults),
                                 clock: harness.hostClock.function, reveal: { _ in })
        host.start()
        host.liveAudio.setCaptureWanted(true)
        #if DIRECT_DISTRIBUTION
        host.liveAudio.start { _, _ in }
        #endif
        host.refresh()
        host.requestPermission(.systemAudioCapture, for: audio.id)
        host.openSettings(for: audio.id)
        #expect(await eventually { harness.locator.asked.value.count >= 2 })
        await settle()
        #expect(host.statuses.allSatisfy { $0.state == .notInstalled })
        // Only the approved identifiers were looked up.
        #expect(Set(harness.locator.asked.value).isSubset(of: Set(ExtensionHost.approvedDescriptors.map(\.bundleIdentifier))))
        #expect(harness.opener.calls.value.isEmpty)
        #expect(harness.connector.attempts.value == 0)
        #expect(!harness.clock.used)
        await host.stopAndWait()
        #expect(!harness.clock.used)
        removeDirectory(harness.folder)
    }

    @Test func installedButNotTurnedOnCostsNothing() async throws {
        let harness = try BackendHarness()
        try harness.install(audio, commandTopics: audioCommands)
        harness.host.start()
        #expect(await eventually { harness.state(audio.id) == .installed })
        // Wanted by the notch, but the user has not turned it on.
        harness.host.liveAudio.setCaptureWanted(true)
        #if DIRECT_DISTRIBUTION
        harness.host.liveAudio.start { _, _ in }
        harness.host.liveAudio.send(.togglePlayPause, current: nil)
        #endif
        await settle()
        #expect(harness.troubleshooting(audio.id) == .installed)
        #expect(harness.opener.calls.value.isEmpty)
        #expect(harness.connector.attempts.value == 0)
        #expect(!harness.clock.used)
        // Turned off: the same.
        harness.host.setEnabled(false, for: audio.id)
        await settle()
        #expect(harness.state(audio.id) == .disabled)
        #expect(harness.opener.calls.value.isEmpty)
        #expect(harness.connector.attempts.value == 0)
        #expect(!harness.clock.used)
        await harness.tearDown()
    }

    @Test func turningOnDoesNotStartAnythingByItself() async throws {
        let (harness, companion) = try await audioHarness()
        await settle()
        #expect(harness.troubleshooting(audio.id) == .ready(running: false, quitByUser: false))
        #expect(companion.launches.value == 0)
        #expect(harness.opener.calls.value.isEmpty)
        #expect(!harness.clock.used)
        await harness.tearDown()
    }

    // MARK: Facts to states

    @Test func connectionFactsMapToStates() async throws {
        let (harness, companion) = try await audioHarness()
        let id = audio.id
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.state(id) == .ready && harness.host.status(of: id)?.lifecycle.link == .connected })
        // Started in the background, never activated.
        #expect(harness.opener.calls.value.count == 1)
        #expect(harness.opener.calls.value.first?.url?.absoluteString == "notchako-liveaudio://background")
        #expect(harness.opener.calls.value.first?.activates == false)
        #expect(harness.host.status(of: id)?.installedVersion == ExtensionVersion(1, 0, 0))
        #expect(harness.host.status(of: id)?.isRunning == true)

        companion.current?.updateStatus(ExtensionStatusReport(state: .active))
        #expect(await eventually { harness.troubleshooting(id) == .active })
        companion.current?.updateStatus(ExtensionStatusReport(state: .suspended))
        #expect(await eventually { harness.troubleshooting(id) == .suspended })
        companion.current?.updateStatus(ExtensionStatusReport(state: .permissionRequired,
                                                              permissions: [.systemAudioCapture: .denied]))
        #expect(await eventually { harness.troubleshooting(id) == .permissionRequired([.systemAudioCapture]) })
        companion.current?.updateStatus(ExtensionStatusReport(state: .error, detail: "tapFailed"))
        #expect(await eventually { harness.troubleshooting(id) == .error(.companionError(detail: "tapFailed")) })
        companion.current?.updateStatus(ExtensionStatusReport(state: .ready))
        #expect(await eventually { harness.state(id) == .ready })

        // The process dies: Disconnected, with the reason kept.
        companion.crash()
        #expect(await eventually { harness.state(id) == .disconnected })
        if case .disconnected(let problem) = harness.troubleshooting(id) {
            #expect(problem != nil)
        } else {
            Issue.record("Expected disconnected")
        }
        await harness.tearDown()
    }

    @Test func connectingIsShownWhileTheCompanionStarts() async throws {
        let (harness, companion) = try await audioHarness()
        let gate = Box(false)
        let previous = harness.opener.onOpen.value
        harness.opener.onOpen.value = { call in
            while !gate.value { try await Task.sleep(nanoseconds: 3_000_000) }
            try await previous?(call)
        }
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.troubleshooting(audio.id) == .connecting })
        gate.value = true
        #expect(await eventually { harness.host.status(of: audio.id)?.lifecycle.link == .connected })
        #expect(companion.launches.value == 1)
        await harness.tearDown()
    }

    @Test func versionProblemsAreShownWithoutStarting() async throws {
        // Too old for this Notchako.
        let old = try await audioHarness(manifest: testManifest(for: audio, version: ExtensionVersion(0, 9, 0)),
                                         expecting: .updateRequired)
        #expect(old.0.troubleshooting(audio.id) == .updateRequired(.extensionVersionBelowMinimum(ExtensionVersion(1, 0, 0))))
        old.0.host.liveAudio.setCaptureWanted(true)
        await settle()
        #expect(old.0.opener.calls.value.isEmpty)
        await old.0.tearDown()

        // Needs a newer Notchako.
        let newer = try await audioHarness(manifest: testManifest(for: audio, minimumHostVersion: ExtensionVersion(9, 0, 0)),
                                           expecting: .incompatible)
        #expect(newer.0.troubleshooting(audio.id) == .incompatible(.hostVersionBelowMinimum(ExtensionVersion(9, 0, 0))))
        newer.0.host.liveAudio.setCaptureWanted(true)
        await settle()
        #expect(newer.0.opener.calls.value.isEmpty)
        await newer.0.tearDown()
    }

    @Test func refusedHandshakeIsAnError() async throws {
        let (harness, companion) = try await audioHarness()
        // The running app speaks a newer contract than the one on disk said.
        companion.welcomeManifest.value = testManifest(for: audio, apiVersion: 2)
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.state(audio.id) == .error })
        #expect(harness.troubleshooting(audio.id) == .error(.refused(.unsupportedAPIVersion)))
        // No retry loop: one start, then it waits for the user.
        await settle()
        harness.host.liveAudio.setCaptureWanted(false)
        harness.host.liveAudio.setCaptureWanted(true)
        await settle()
        #expect(harness.opener.backgroundLaunches == 1)
        // Refresh is the user asking again.
        companion.welcomeManifest.value = companion.manifest
        companion.crash()
        harness.host.refresh()
        #expect(await eventually { harness.host.status(of: audio.id)?.lifecycle.link == .connected })
        await harness.tearDown()
    }

    @Test func failedAndSlowStartsAreErrors() async throws {
        let (harness, _) = try await audioHarness()
        struct Refused: LocalizedError { var errorDescription: String? { "No." } }
        harness.opener.onOpen.value = { _ in throw Refused() }
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.troubleshooting(audio.id) == .error(.couldNotStart) })
        // The app opens but never listens.
        harness.opener.onOpen.value = { _ in }
        harness.host.refresh()
        #expect(await eventually { harness.troubleshooting(audio.id) == .error(.timedOut(.launch)) })
        await harness.tearDown()
    }

    // MARK: Trust

    @Test func untrustedAppIsNeverStarted() async throws {
        let harness = try BackendHarness()
        let companion = try harness.install(audio, commandTopics: audioCommands)
        harness.inspector.unsigned.mutate { $0.insert(companion.bundle) }
        harness.host.start()
        harness.host.setEnabled(true, for: audio.id)
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.state(audio.id) == .error })
        #expect(harness.troubleshooting(audio.id) == .error(.notTrusted(.unsigned)))
        harness.host.openSettings(for: audio.id)
        await settle()
        #expect(harness.opener.calls.value.isEmpty)
        #expect(harness.connector.attempts.value == 0)
        await harness.tearDown()
    }

    @Test func buildWithoutTeamCannotVerifyAnything() async throws {
        let harness = try BackendHarness(ownTeam: nil)
        try harness.install(audio, commandTopics: audioCommands)
        harness.host.start()
        harness.host.setEnabled(true, for: audio.id)
        harness.host.liveAudio.setCaptureWanted(true)
        harness.host.openSettings(for: audio.id)
        #expect(await eventually { harness.host.statuses.allSatisfy { $0.state == .error } })
        for status in harness.host.statuses {
            #expect(status.troubleshooting == .error(.cannotVerify))
        }
        #expect(harness.host.status(of: audio.id)?.location != nil)
        await settle()
        #expect(harness.opener.calls.value.isEmpty)
        #expect(harness.connector.attempts.value == 0)
        #expect(!harness.clock.used)
        #expect(!harness.host.liveAudio.isConnected)
        await harness.tearDown()
    }

    // MARK: Need

    #if DIRECT_DISTRIBUTION
    @Test func liveAudioIsNeededForLevelsOrNowPlaying() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        #expect(await eventually { companion.received(AudioCaptureCommand.self).last?.enabled == true })
        live.start { _, _ in }
        live.setCaptureWanted(false)
        await settle()
        // Now playing still wants it.
        #expect(live.isConnected)
        #expect(companion.hostGone.value.isEmpty)
        live.stop()
        #expect(await eventually { companion.hostGone.value == [.goodbye(.idle, fromPeer: true)] })
        #expect(await eventually { !live.isConnected && harness.state(audio.id) == .ready })
        // Wanted again: the same app is reached without a second start.
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        #expect(companion.launches.value == 1)
        await harness.tearDown()
    }

    @Test func momentaryPlaybackCommandsNeverQueueForConnection() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        var current: NowPlayingInfo?
        live.start { info, _ in current = info }
        let raw = try ExtensionCommand(PlaybackCommand(action: .next))
        #expect(!harness.backend.sendConnected(raw, to: audio.id))
        live.send(.next, current: nil)
        live.send(.previous, current: nil)
        #expect(await eventually { live.isConnected })
        await settle()
        #expect(companion.received(PlaybackCommand.self).isEmpty)
        // A fresh, observed track and a connected transport are both needed.
        let snapshot = NowPlayingSnapshot(title: "Fixture", artist: "", album: "", bundleIdentifier: "fixture",
                                          applicationBundleIdentifier: "fixture", playing: true, rate: 1,
                                          duration: 10, elapsed: 1, timestamp: nil, shuffleMode: 1,
                                          repeatMode: 1, supportedCommands: [])
        try companion.send(NowPlayingEvent(info: snapshot))
        #expect(await eventually { current?.title == "Fixture" })
        live.send(.next, current: current)
        live.send(.previous, current: current)
        #expect(await eventually { companion.received(PlaybackCommand.self).count == 2 })
        #expect(companion.received(PlaybackCommand.self).map(\.action) == [.next, .previous])
        harness.host.setCapturePresentationAllowed(false)
        #expect(!harness.backend.sendConnected(raw, to: audio.id))
        await harness.tearDown()
    }
    #else
    /// App Store with companions: only the bars make it wanted.
    @Test func liveAudioIsNeededOnlyForLevels() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        #expect(await eventually { companion.received(AudioCaptureCommand.self).last?.enabled == true })
        live.setCaptureWanted(false)
        #expect(await eventually { companion.hostGone.value == [.goodbye(.idle, fromPeer: true)] })
        #expect(await eventually { !live.isConnected && harness.state(audio.id) == .ready })
        #expect(companion.received(NowPlayingSubscription.self).isEmpty)
        #expect(companion.received(PlaybackCommand.self).isEmpty)
        await harness.tearDown()
    }
    #endif

    @Test func userQuitIsRespectedUntilTheUserActs() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        await companion.quitByUser()
        harness.workspace.running.remove(audio.bundleIdentifier)
        harness.workspace.send(.terminated(bundleIdentifier: audio.bundleIdentifier))
        #expect(await eventually { harness.troubleshooting(audio.id) == .ready(running: false, quitByUser: true) })
        // Still wanted by the notch, but never started again on its own.
        live.setCaptureWanted(false)
        live.setCaptureWanted(true)
        harness.host.refresh()
        await settle()
        #expect(companion.launches.value == 1)
        #expect(!live.isConnected)
        // The user turns it off and on again: allowed to start.
        harness.host.setEnabled(false, for: audio.id)
        harness.host.setEnabled(true, for: audio.id)
        #expect(await eventually { live.isConnected })
        #expect(companion.launches.value == 2)
        await harness.tearDown()
    }

    @Test func userQuitThenOpenedByHandConnectsAgain() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        await companion.quitByUser()
        #expect(await eventually { harness.host.status(of: audio.id)?.quitByUser == true })
        // The user starts it from Finder.
        try companion.launch()
        harness.workspace.send(.launched(bundleIdentifier: audio.bundleIdentifier))
        #expect(await eventually { live.isConnected })
        #expect(harness.opener.backgroundLaunches == 1)
        await harness.tearDown()
    }

    @Test func turningOffShutsTheCompanionDown() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        try companion.send(ExtensionActivityRequest(kind: .visualization, priority: .ambient))
        #expect(await eventually { harness.host.presentedActivity != nil })
        harness.host.setEnabled(false, for: audio.id)
        #expect(harness.host.presentedActivity == nil)
        #expect(harness.state(audio.id) == .disabled)
        #expect(await eventually { companion.hostGone.value == [.goodbye(.disabled, fromPeer: true)] })
        #expect(await eventually { companion.lifecycleActions.last == .shutdown })
        #expect(!live.isConnected)
        // Nothing of it runs or is sent afterwards.
        #if DIRECT_DISTRIBUTION
        live.send(.next, current: nil)
        await settle()
        #expect(companion.received(PlaybackCommand.self).isEmpty)
        #else
        let captures = companion.received(AudioCaptureCommand.self).count
        live.setCaptureWanted(false)
        live.setCaptureWanted(true)
        await settle()
        #expect(companion.received(AudioCaptureCommand.self).count == captures)
        #endif
        #expect(companion.launches.value == 1)
        await harness.tearDown()
    }

    // MARK: Sleep and quit

    @Test func sleepRevokesCaptureAndWakeRequiresFreshIntent() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        #expect(await eventually { companion.received(AudioCaptureCommand.self).contains { $0.enabled } })
        harness.workspace.send(.willSleep)
        #expect(await eventually { companion.lifecycleActions.contains(.suspend) })
        #expect(await eventually { !live.isConnected })
        #expect(!live.captureWanted)
        #expect(!live.snapshot().live && live.snapshot().levels == [0, 0, 0, 0])
        let before = companion.received(AudioCaptureCommand.self).filter(\.enabled).count
        live.setCaptureWanted(true) // stale UI request during sleep
        harness.workspace.send(.didWake)
        await settle()
        #expect(!live.captureWanted)
        #expect(companion.received(AudioCaptureCommand.self).filter(\.enabled).count == before)
        #expect(!live.isConnected)
        // Fresh authoritative model/user intent may start a new generation.
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        #expect(await eventually { companion.received(AudioCaptureCommand.self).filter(\.enabled).count > before })
        await harness.tearDown()
    }

    @Test func companionLostDuringSleepIsNotRelaunchedWithoutFreshIntent() async throws {
        let (harness, companion) = try await audioHarness()
        let live = harness.host.liveAudio
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        harness.workspace.send(.willSleep)
        #expect(await eventually { !live.isConnected })
        await companion.current?.stop(.idle)
        companion.crash()
        harness.workspace.send(.didWake)
        await settle()
        #expect(!live.isConnected)
        #expect(companion.launches.value == 1)
        live.setCaptureWanted(true)
        #expect(await eventually { live.isConnected })
        #expect(companion.launches.value == 2)
        await harness.tearDown()
    }

    @Test func quittingSaysGoodbyeToEveryCompanion() async throws {
        let (harness, companion) = try await audioHarness()
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.host.liveAudio.isConnected })
        let started = Date()
        await harness.host.stopAndWait()
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(await eventually { companion.hostGone.value == [.goodbye(.hostQuit, fromPeer: true)] })
        #expect(!harness.workspace.watching)
        removeDirectory(harness.folder)
    }

    // MARK: Page facts

    @Test func pageFactsForLiveAudio() async throws {
        let (harness, companion) = try await audioHarness()
        let host = harness.host
        #expect(host.status(of: audio.id)?.isOutsideApplicationsFolder == false)
        #expect(!host.liveAudioIsCapturing)
        #if DIRECT_DISTRIBUTION
        host.liveAudio.start { _, _ in }
        #endif
        host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { host.liveAudio.isConnected })
        companion.current?.updateStatus(ExtensionStatusReport(state: .active))
        #expect(await eventually { host.liveAudioIsCapturing })
        #if DIRECT_DISTRIBUTION
        let snapshot = NowPlayingSnapshot(title: "Song", artist: "A", album: "B", bundleIdentifier: "com.apple.WebKit.GPU",
                                          applicationBundleIdentifier: "com.apple.Safari", playing: true, rate: 1,
                                          duration: 100, elapsed: 1, timestamp: nil, shuffleMode: nil, repeatMode: nil,
                                          supportedCommands: [])
        try companion.send(NowPlayingEvent(info: snapshot))
        #expect(await eventually { host.liveAudioPlayingApplication == "com.apple.Safari" })
        companion.crash()
        #expect(await eventually { host.liveAudioPlayingApplication == nil && !host.liveAudioIsCapturing })
        #else
        companion.crash()
        #expect(await eventually { !host.liveAudioIsCapturing })
        #endif
        await harness.tearDown()
    }

    @Test func revealAndOpenSettingsGoThroughTheCheckedApp() async throws {
        let harness = try BackendHarness()
        let companion = try harness.install(audio, commandTopics: audioCommands)
        var revealed: [URL] = []
        let host = ExtensionHost(backend: harness.backend, preferences: ExtensionPreferenceStore(defaults: harness.defaults),
                                 clock: harness.hostClock.function, reveal: { revealed.append($0) })
        host.start()
        #expect(await eventually { host.status(of: audio.id)?.state == .installed })
        host.revealInFinder(audio.id)
        #expect(revealed == [companion.bundle])
        // Not turned on: its own window opens, activated, after the signature check.
        host.openSettings(for: audio.id)
        #expect(await eventually { harness.opener.calls.value.count == 1 })
        #expect(harness.opener.calls.value.first?.url?.absoluteString == "notchako-liveaudio://settings")
        #expect(harness.opener.calls.value.first?.activates == true)
        #expect(companion.launches.value == 0)
        await host.stopAndWait()
        removeDirectory(harness.folder)
    }

    @Test func troubleshootingCoversEveryState() {
        let descriptor = audio
        func status(_ lifecycle: ExtensionLifecycle, error: ExtensionError? = nil) -> ExtensionStatus {
            var report = ExtensionBackendReport(id: descriptor.id)
            report.installation = lifecycle.installation
            report.compatibility = lifecycle.compatibility
            report.link = lifecycle.link
            report.reported = lifecycle.report
            report.hasFailure = lifecycle.hasFailure
            report.lastError = error
            return ExtensionStatus(descriptor: descriptor, report: report, preference: lifecycle.preference)
        }
        var seen = Set<ExtensionLifecycleState>()
        let cases: [(ExtensionStatus, ExtensionTroubleshooting)] = [
            (status(ExtensionLifecycle()), .notInstalled),
            (status(ExtensionLifecycle(installation: .present)), .installed),
            (status(ExtensionLifecycle(installation: .present, preference: .disabled)), .disabled),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, link: .connecting)), .connecting),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled)), .ready(running: false, quitByUser: false)),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, link: .connected, report: .active)), .active),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, link: .connected, report: .suspended)),
             .suspended),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, link: .lost), error: .timeout(.response)),
             .disconnected(.timedOut(.response))),
            (status(ExtensionLifecycle(installation: .present, compatibility: .incompatible(.apiVersionTooNew(3)))),
             .incompatible(.apiVersionTooNew(3))),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, report: .permissionRequired)),
             .permissionRequired([.systemAudioCapture])),
            (status(ExtensionLifecycle(installation: .present, compatibility: .updateRequired(.apiVersionTooOld(0)))),
             .updateRequired(.apiVersionTooOld(0))),
            (status(ExtensionLifecycle(installation: .untrusted), error: .untrusted(.teamMismatch)),
             .error(.notTrusted(.teamMismatch))),
            (status(ExtensionLifecycle(installation: .untrusted), error: .untrusted(.hostUnsigned)), .error(.cannotVerify)),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, hasFailure: true),
                    error: .launchFailed("x")), .error(.couldNotStart)),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, hasFailure: true),
                    error: .rejected(.busy, "")), .error(.refused(.busy))),
            (status(ExtensionLifecycle(installation: .present, preference: .enabled, hasFailure: true),
                    error: .payloadTooLarge(1)), .error(.misbehaved)),
        ]
        for (status, expected) in cases {
            seen.insert(status.state)
            #expect(status.troubleshooting == expected)
        }
        #expect(seen == Set(ExtensionLifecycleState.allCases))
        var outside = status(ExtensionLifecycle(installation: .present))
        outside.location = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Downloads/X.app")
        #expect(outside.isOutsideApplicationsFolder)
        outside.location = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Applications/Tools/X.app")
        #expect(!outside.isOutsideApplicationsFolder)
    }

    #if NOTCHWHO_EXTENSION
    // MARK: NotchWho

    private let face = NotchWhoExtension.descriptor

    @Test func notchWhoIsNeededFromAClickUntilItsActivityEndsPlusGrace() async throws {
        let harness = try BackendHarness(sessionGrace: 0.5)
        let companion = try harness.install(face, commandTopics: [NotchWhoCommand.topic])
        let host = harness.host
        host.start()
        host.setEnabled(true, for: face.id)
        #expect(await eventually { harness.state(face.id) == .ready })
        await settle()
        #expect(companion.launches.value == 0)
        #expect(!harness.clock.used)
        #expect(host.notchWhoActions == [.startTest, .openEnrollment, .openSettings])

        host.startTest()
        #expect(await eventually { companion.received(NotchWhoCommand.self).map(\.action) == [.startTest] })
        let session = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        try companion.send(session)
        try companion.send(NotchWhoPhaseEvent(activity: session.id, phase: .searching))
        #expect(await eventually { host.notchWho.phase == .searching })
        #expect(host.notchWhoActions.contains(.cancel))
        // Still running long after the grace: the activity keeps it wanted.
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(companion.hostGone.value.isEmpty)
        try companion.send(NotchWhoPhaseEvent(activity: session.id, phase: .welcome))
        try companion.send(ExtensionActivityEnd(id: session.id))
        #expect(await eventually { host.presentedActivity == nil })
        // Then a goodbye once the grace is over.
        #expect(await eventually { companion.hostGone.value == [.goodbye(.idle, fromPeer: true)] })
        #expect(companion.launches.value == 1)
        await harness.tearDown()
    }

    @Test func notchWhoStatusDecidesWhatCanRun() async throws {
        let harness = try BackendHarness(sessionGrace: 5)
        let companion = try harness.install(face, commandTopics: [NotchWhoCommand.topic])
        let host = harness.host
        host.start()
        #expect(await eventually { harness.state(face.id) == .installed })
        // Not turned on: only its own windows.
        #expect(host.notchWhoActions == [.openEnrollment, .openSettings])
        host.setEnabled(true, for: face.id)
        host.openSettings(for: face.id)
        #expect(await eventually { companion.lifecycleActions == [.openSettings] })
        try companion.send(NotchWhoStatusEvent(recognitionEnabled: true, modelsReady: true, hasProfile: false, busy: false))
        #expect(await eventually { host.notchWhoStatus?.hasProfile == false })
        #expect(!host.notchWhoActions.contains(.startTest))
        try companion.send(NotchWhoStatusEvent(recognitionEnabled: true, modelsReady: true, hasProfile: true, busy: false))
        #expect(await eventually { host.notchWhoActions.contains(.startTest) })
        // The mirror holds the camera.
        host.notchWho.hostCameraChanged(inUse: true)
        #expect(!host.notchWhoActions.contains(.startTest))
        #expect(await eventually { companion.received(NotchWhoCommand.self).last?.action == .hostCameraBusy })
        await harness.tearDown()
    }
    #endif
}
#endif
