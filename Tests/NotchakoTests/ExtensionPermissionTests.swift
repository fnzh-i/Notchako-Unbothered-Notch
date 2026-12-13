#if EXTENSION_HOST
import BrowserLiveAudioContract
import Foundation
import ImageIO
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import SwiftUI
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

/// The permission button on the Extensions page, and the status a companion
/// opened by hand shows there. Nothing here asks macOS for anything: the
/// companions are fakes and the System Settings opener is recorded.
@MainActor
@Suite(.serialized) struct ExtensionPermissionTests {
    private let audio = BrowserLiveAudioExtension.descriptor
    private let audioCommands: Set<String> = [AudioCaptureCommand.topic, NowPlayingSubscription.topic, PlaybackCommand.topic]

    private func status(_ descriptor: ExtensionDescriptor, enabled: Bool = true,
                        installation: ExtensionLifecycle.Installation = .present,
                        compatibility: ExtensionCompatibility = .compatible,
                        permissions: [ExtensionPermission: ExtensionPermissionStatus]) -> ExtensionStatus {
        var report = ExtensionBackendReport(id: descriptor.id)
        report.installation = installation
        report.compatibility = compatibility
        report.reported = .ready
        report.permissions = permissions
        return ExtensionStatus(descriptor: descriptor, report: report, preference: enabled ? .enabled : .disabled)
    }

    private func requests(_ backend: RecordingBackend, _ id: ExtensionIdentifier) -> [ExtensionLifecycleCommand] {
        backend.sent(ExtensionLifecycleCommand.self, to: id).filter { $0.action == .requestPermission }
    }

    // MARK: What the page offers

    @Test func hintFollowsWhatTheCompanionReported() {
        let ask = ExtensionPermissionHint(permission: .systemAudioCapture, need: .ask)
        let settings = ExtensionPermissionHint(permission: .systemAudioCapture, need: .openPrivacySettings)
        #expect(status(audio, permissions: [.systemAudioCapture: .notDetermined]).permissionHint == ask)
        #expect(status(audio, permissions: [.systemAudioCapture: .denied]).permissionHint == settings)
        for answered in [ExtensionPermissionStatus.granted, .unknown, .restricted] {
            #expect(status(audio, permissions: [.systemAudioCapture: answered]).permissionHint == nil)
        }
        // Nothing reported yet: nothing to offer.
        #expect(status(audio, permissions: [:]).permissionHint == nil)
        // Turned off, missing, untrusted or incompatible: no button.
        #expect(status(audio, enabled: false, permissions: [.systemAudioCapture: .notDetermined]).permissionHint == nil)
        #expect(status(audio, installation: .missing, permissions: [.systemAudioCapture: .notDetermined]).permissionHint == nil)
        #expect(status(audio, installation: .untrusted, permissions: [.systemAudioCapture: .notDetermined]).permissionHint == nil)
        #expect(status(audio, compatibility: ExtensionCompatibility(failing: .apiVersionTooNew(9)),
                       permissions: [.systemAudioCapture: .notDetermined]).permissionHint == nil)
        // A permission the extension does not use is ignored.
        #expect(status(audio, permissions: [.camera: .notDetermined]).permissionHint == nil)
    }

    @Test func privacyPanesAndWording() {
        #expect(ExtensionPermissionHint.privacySettingsURL(for: .camera)?.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
        #expect(ExtensionPermissionHint.privacySettingsURL(for: .systemAudioCapture)?.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        #expect(ExtensionPermissionHint.privacySettingsURL(for: "somethingElse") == nil)
        let camera = ExtensionPermissionHint(permission: .camera, need: .ask)
        #expect(camera.buttonTitle == "Allow Camera…")
        #expect(camera.line == "Needs camera access")
        let denied = ExtensionPermissionHint(permission: .camera, need: .openPrivacySettings)
        #expect(denied.buttonTitle == "Privacy Settings…")
        #expect(denied.line == "Camera access is off")
        #expect(ExtensionPermissionHint(permission: .systemAudioCapture, need: .ask).buttonTitle == "Allow Audio…")
    }

    // MARK: Only from a click

    @Test func aReportedHintNeverAsksByItself() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio.id)
        backend.connect(audio.id)
        var report = ExtensionBackendReport(id: audio.id)
        report.installation = .present
        report.link = .connected
        report.reported = .ready
        report.permissions = [.systemAudioCapture: .notDetermined]
        backend.onStatusChange?(report)
        #expect(host.status(of: audio.id)?.permissionHint?.need == .ask)
        #expect(requests(backend, audio.id).isEmpty)
        #expect(backend.opened.isEmpty)
        // The click.
        host.requestPermission(.systemAudioCapture, for: audio.id)
        #expect(requests(backend, audio.id) == [ExtensionLifecycleCommand(action: .requestPermission,
                                                                          permission: .systemAudioCapture)])
    }

    @Test func deniedOpensThePrivacyPaneAndAsksNothing() {
        let backend = RecordingBackend()
        let defaults = UserDefaults(suiteName: "notchako.tests.permissions.\(UUID().uuidString)")!
        var opened: [URL] = []
        let host = ExtensionHost(backend: backend, preferences: ExtensionPreferenceStore(defaults: defaults),
                                 reveal: { _ in }, openURL: { opened.append($0) })
        host.start()
        host.setEnabled(true, for: audio.id)
        backend.connect(audio.id)
        backend.clearSent()
        host.openPrivacySettings(for: .systemAudioCapture)
        #expect(opened.map(\.absoluteString) == ["x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"])
        host.openPrivacySettings(for: "somethingElse")
        #expect(opened.count == 1)
        #expect(backend.sent.isEmpty)
    }

    /// Offscreen only. Set NOTCHAKO_PANE_RENDER_DIR to also write the PNG.
    @Test func paneRendersThePermissionButtons() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        func report(_ id: ExtensionIdentifier, _ permissions: [ExtensionPermission: ExtensionPermissionStatus]) {
            host.setEnabled(true, for: id)
            var report = ExtensionBackendReport(id: id)
            report.installation = .present
            report.reported = .ready
            report.permissions = permissions
            backend.onStatusChange?(report)
        }
        report(audio.id, [.systemAudioCapture: .notDetermined])
        #if NOTCHWHO_EXTENSION
        report(NotchWhoExtension.identifier, [.camera: .denied])
        #endif
        #expect(host.statuses.allSatisfy { $0.permissionHint != nil })
        let renderer = ImageRenderer(content: ExtensionsPane(host: host).frame(width: 500).padding().background(.black))
        let image = try #require(renderer.cgImage)
        #expect(image.width >= 500)
        // Rendering asks for nothing.
        #expect(requests(backend, audio.id).isEmpty)
        #expect(backend.opened.isEmpty)
        guard let folder = ProcessInfo.processInfo.environment["NOTCHAKO_PANE_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("extensions-pane-permissions.png") as CFURL
        let destination = try #require(CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    // MARK: Opened by hand

    /// Browser Live Audio installed and turned on, but nothing in Notchako needs it.
    private func idleAudio(status: ExtensionStatusReport) async throws -> (BackendHarness, FakeCompanion) {
        let harness = try BackendHarness()
        let companion = try harness.install(audio, status: status, commandTopics: audioCommands)
        harness.host.start()
        harness.host.setEnabled(true, for: audio.id)
        #expect(await eventually { harness.state(audio.id) == .ready })
        return (harness, companion)
    }

    @Test func openedByHandShowsItsStatusThenIsLeftAlone() async throws {
        let consent = ExtensionStatusReport(state: .ready, permissions: [.systemAudioCapture: .notDetermined])
        let (harness, companion) = try await idleAudio(status: consent)
        #expect(harness.host.status(of: audio.id)?.permissionHint == nil)
        // The user opens it from Finder.
        try companion.launch()
        harness.workspace.running.insert(audio.bundleIdentifier)
        harness.workspace.send(.launched(bundleIdentifier: audio.bundleIdentifier))
        #expect(await eventually { harness.host.status(of: audio.id)?.permissionHint?.need == .ask })
        // One look, then goodbye: nothing keeps it alive for Notchako.
        #expect(await eventually { companion.hostGone.value == [.goodbye(.idle, fromPeer: true)] })
        #expect(await eventually { harness.host.status(of: audio.id)?.lifecycle.link == .idle })
        #expect(harness.state(audio.id) == .ready)
        #expect(harness.host.status(of: audio.id)?.permissionHint?.need == .ask)
        #expect(harness.opener.calls.value.isEmpty)
        #expect(companion.launches.value == 1)
        #expect(companion.received(AudioCaptureCommand.self).allSatisfy { !$0.enabled })
        // The click still works afterwards: it starts the companion again only because it is needed then.
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.host.liveAudio.isConnected })
        await harness.tearDown()
    }

    @Test func openedByHandWaitsForTheAppInsteadOfStartingIt() async throws {
        let (harness, companion) = try await idleAudio(status: ExtensionStatusReport(state: .ready))
        // macOS reports the launch before the app listens.
        harness.workspace.send(.launched(bundleIdentifier: audio.bundleIdentifier))
        #expect(await eventually { harness.connector.attempts.value >= 2 })
        try companion.launch()
        #expect(await eventually { companion.hostGone.value == [.goodbye(.idle, fromPeer: true)] })
        #expect(harness.opener.calls.value.isEmpty)
        #expect(companion.launches.value == 1)
        await harness.tearDown()
    }

    @Test func openedByHandAndQuitAtOnceShowsNoError() async throws {
        let (harness, companion) = try await idleAudio(status: ExtensionStatusReport(state: .ready))
        // Launched, but it never listens (it quit straight away).
        harness.workspace.send(.launched(bundleIdentifier: audio.bundleIdentifier))
        // It waits the usual launch time for the app to listen, then gives up quietly.
        let retries = Int(ExtensionRuntime.launchTimeout / ExtensionRuntime.connectRetryInterval)
        #expect(await eventually(timeout: 10) {
            harness.clock.sleeps.value.filter { $0 == ExtensionRuntime.connectRetryInterval }.count >= retries
        })
        #expect(await eventually { harness.host.status(of: audio.id)?.lifecycle.link == .idle })
        await settle()
        #expect(harness.state(audio.id) == .ready)
        #expect(harness.host.status(of: audio.id)?.lastError == nil)
        #expect(harness.opener.calls.value.isEmpty)
        #expect(companion.launches.value == 0)
        // Not held back: the next need starts it normally.
        harness.host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { harness.host.liveAudio.isConnected })
        #expect(harness.opener.backgroundLaunches == 1)
        await harness.tearDown()
    }

    @Test func openedByHandWhileOffIsNotContacted() async throws {
        let harness = try BackendHarness()
        let companion = try harness.install(audio, commandTopics: audioCommands)
        harness.host.start()
        #expect(await eventually { harness.state(audio.id) == .installed })
        try companion.launch()
        harness.workspace.send(.launched(bundleIdentifier: audio.bundleIdentifier))
        await settle()
        #expect(harness.connector.attempts.value == 0)
        #expect(companion.hostGone.value.isEmpty)
        await harness.tearDown()
    }

    #if NOTCHWHO_EXTENSION
    // MARK: NotchWho

    private let face = NotchWhoExtension.descriptor

    @Test func notchWhoCameraHintAsksOnlyAfterTheClick() async throws {
        let harness = try BackendHarness(sessionGrace: 0.5)
        let never = ExtensionStatusReport(state: .ready, permissions: [.camera: .notDetermined])
        let companion = try harness.install(face, status: never, commandTopics: [NotchWhoCommand.topic])
        let host = harness.host
        host.start()
        host.setEnabled(true, for: face.id)
        #expect(await eventually { harness.state(face.id) == .ready })
        // Opened by hand: its status reaches the page, nothing is asked.
        try companion.launch()
        harness.workspace.send(.launched(bundleIdentifier: face.bundleIdentifier))
        let ask = ExtensionPermissionHint(permission: .camera, need: .ask)
        #expect(await eventually { host.status(of: face.id)?.permissionHint == ask })
        #expect(await eventually { companion.hostGone.value == [.goodbye(.idle, fromPeer: true)] })
        #expect(companion.lifecycleActions.isEmpty)

        // The user quits it; the click starts it again and the request reaches it.
        await companion.quitByUser()
        harness.workspace.running.remove(face.bundleIdentifier)
        harness.workspace.send(.terminated(bundleIdentifier: face.bundleIdentifier))
        host.requestPermission(.camera, for: face.id)
        #expect(await eventually { companion.lifecycleActions == [.requestPermission] })
        #expect(companion.received(ExtensionLifecycleCommand.self).first?.permission == .camera)
        #expect(harness.opener.backgroundLaunches == 1)
        #expect(harness.opener.calls.value.allSatisfy { !$0.activates })
        // NotchWho answers once macOS has asked; the button goes away.
        companion.current?.updateStatus(ExtensionStatusReport(state: .ready, permissions: [.camera: .granted]))
        #expect(await eventually { host.status(of: face.id)?.permissionHint == nil })
        // Then it is let go after the short grace.
        #expect(await eventually { companion.hostGone.value.filter { $0 == .goodbye(.idle, fromPeer: true) }.count == 2 })
        await harness.tearDown()
    }

    @Test func notchWhoDeniedOffersThePrivacyPane() {
        let denied = status(face, permissions: [.camera: .denied])
        #expect(denied.permissionHint == ExtensionPermissionHint(permission: .camera, need: .openPrivacySettings))
        #expect(denied.permissionHint?.privacySettingsURL?.absoluteString
            == "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
        #expect(status(face, permissions: [.camera: .granted]).permissionHint == nil)
    }

    @Test func notchWhoRequestFromTheClickMakesItWantedForAMoment() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face.id)
        backend.delivers = true
        host.requestPermission(.camera, for: face.id)
        #expect(backend.needed[face.id] == true)
        #expect(backend.userActions == [face.id])
        #expect(requests(backend, face.id) == [ExtensionLifecycleCommand(action: .requestPermission, permission: .camera)])
        #expect(backend.opened.isEmpty)
        // Nothing can start it: its own window explains the permission.
        backend.delivers = false
        host.requestPermission(.camera, for: face.id)
        #expect(backend.opened.count == 1)
    }
    #endif
}
#endif
