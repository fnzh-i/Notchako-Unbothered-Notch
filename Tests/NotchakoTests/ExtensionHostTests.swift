#if EXTENSION_HOST
import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
import Testing
@testable import Notchako

@MainActor
@Suite struct ExtensionHostTests {
    private let audio = BrowserLiveAudioExtension.identifier

    @Test func approvedListMatchesTheEdition() {
        let ids = ExtensionHost.approvedDescriptors.map(\.id)
        #if NOTCHWHO_EXTENSION
        #expect(ids == ["dev.fnsh.notchwho", "dev.fnsh.notchako.audio"])
        #else
        // App Store builds never list experimental extensions.
        #expect(ids == ["dev.fnsh.notchako.audio"])
        #endif
        #expect(ExtensionHost.approvedDescriptors.allSatisfy { $0.isWellFormed })
    }

    @Test func inertBackendShowsNotInstalledForEverything() {
        let defaults = UserDefaults(suiteName: "notchako.tests.inert.\(UUID().uuidString)")!
        let store = ExtensionPreferenceStore(defaults: defaults)
        // Even an extension the user turned on reads Not installed: nothing is faked.
        store.set(.enabled, for: audio)
        let host = ExtensionHost(backend: InertExtensionBackend(), preferences: store)
        host.start()
        host.refresh()
        #expect(host.statuses.map(\.id) == ExtensionHost.approvedDescriptors.map(\.id))
        for status in host.statuses {
            #expect(status.state == .notInstalled)
            #expect(status.installedVersion == nil)
            #expect(status.location == nil)
            #expect(!status.isRunning)
            #expect(status.lastError == nil)
        }
        host.setEnabled(true, for: audio)
        host.openSettings(for: audio)
        host.requestPermission(.systemAudioCapture, for: audio)
        host.revealInFinder(audio)
        #expect(host.status(of: audio)?.state == .notInstalled)
        #expect(host.presentedActivity == nil)
        host.liveAudio.setCaptureWanted(true)
        #expect(!host.liveAudio.snapshot().live)
        host.stop()
    }

    @Test func preferencesPersistPerExtension() {
        let defaults = UserDefaults(suiteName: "notchako.tests.prefs.\(UUID().uuidString)")!
        let store = ExtensionPreferenceStore(defaults: defaults)
        #expect(store.preference(for: audio) == .undecided)
        let host = ExtensionHost(backend: RecordingBackend(), preferences: store)
        #expect(host.status(of: audio)?.lifecycle.preference == .undecided)
        host.setEnabled(true, for: audio)
        #expect(store.preference(for: audio) == .enabled)
        #expect(host.status(of: audio)?.isEnabled == true)
        // A new launch reads the same choice back.
        let again = ExtensionHost(backend: RecordingBackend(), preferences: ExtensionPreferenceStore(defaults: defaults))
        #expect(again.status(of: audio)?.isEnabled == true)
        again.setEnabled(false, for: audio)
        #expect(ExtensionPreferenceStore(defaults: defaults).preference(for: audio) == .disabled)
        store.set(.undecided, for: audio)
        #expect(defaults.object(forKey: ExtensionPreferenceStore.keyPrefix + audio.rawValue) == nil)
        // Unknown extensions are ignored.
        host.setEnabled(true, for: "com.example.other")
        #expect(host.status(of: "com.example.other") == nil)
    }

    @Test func startTellsTheBackendThePreferencesFirst() {
        let (host, backend, defaults) = makeTestHost()
        ExtensionPreferenceStore(defaults: defaults).set(.disabled, for: audio)
        let fresh = ExtensionHost(backend: backend, preferences: ExtensionPreferenceStore(defaults: defaults))
        fresh.start()
        #expect(backend.preferences[audio] == .disabled)
        #expect(backend.started == ExtensionHost.approvedDescriptors.map(\.id))
        fresh.start()
        #expect(backend.stops == 0)
        fresh.stop()
        #expect(backend.stops == 1)
        _ = host
    }

    @Test func statusFollowsTheBackendAndThePreference() {
        let (host, backend, _) = makeTestHost()
        host.start()
        backend.connect(audio)
        // Connected but not turned on: the user still decides.
        #expect(host.status(of: audio)?.state == .installed)
        #expect(host.status(of: audio)?.installedVersion == ExtensionVersion(1, 0, 0))
        host.setEnabled(true, for: audio)
        #expect(backend.preferences[audio] == .enabled)
        #expect(host.status(of: audio)?.state == .ready)
        backend.disconnect(audio)
        #expect(host.status(of: audio)?.state == .disconnected)
        host.setEnabled(false, for: audio)
        #expect(host.status(of: audio)?.state == .disabled)
    }

    @Test func eventsFromDisabledOrUnknownExtensionsAreIgnored() {
        let (host, backend, _) = makeTestHost()
        host.start()
        backend.connect(audio)
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient), from: audio)
        #expect(host.presentedActivity == nil)      // not turned on
        host.setEnabled(true, for: audio)
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient), from: "com.example.other")
        #expect(host.presentedActivity == nil)
        let request = ExtensionActivityRequest(kind: .visualization, priority: .ambient)
        backend.emit(request, from: audio)
        #expect(host.presentedActivity?.id == request.id)
        backend.emit(ExtensionActivityEnd(id: request.id), from: audio)
        #expect(host.presentedActivity == nil)
    }

    @Test func disconnectAndTurningOffRemoveTheActivities() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        backend.connect(audio)
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient), from: audio)
        #expect(host.presentedActivity != nil)
        backend.disconnect(audio)
        #expect(host.presentedActivity == nil)
        backend.connect(audio)
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient), from: audio)
        host.setEnabled(false, for: audio)
        #expect(host.presentedActivity == nil)
        #expect(host.coordinator.activities.isEmpty)
    }

    @Test func permissionAndSettingsGoThroughTheCompanion() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        // Not connected: its own window asks.
        host.requestPermission(.systemAudioCapture, for: audio)
        #expect(backend.opened.count == 1)
        backend.connect(audio)
        backend.clearSent()
        host.requestPermission(.systemAudioCapture, for: audio)
        let asked = backend.sent(ExtensionLifecycleCommand.self, to: audio)
        #expect(asked == [ExtensionLifecycleCommand(action: .requestPermission, permission: .systemAudioCapture)])
        // A permission the extension does not use is never asked for.
        host.requestPermission(.camera, for: audio)
        #expect(backend.sent(ExtensionLifecycleCommand.self, to: audio).count == 1)
        host.openSettings(for: audio)
        #expect(backend.opened.last.map { $0.0 == audio && $0.1 } == true)
    }

    @Test func expiringActivitiesEndWithoutHelp() async throws {
        let clock = TestClock()
        let (host, backend, _) = makeTestHost(clock: clock)
        host.start()
        host.setEnabled(true, for: audio)
        backend.connect(audio)
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient, timeToLive: 0.05), from: audio)
        #expect(host.presentedActivity != nil)
        clock.now += 1
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.coordinator.activities.isEmpty)
        #expect(host.presentedActivity == nil)
    }
}
#endif
