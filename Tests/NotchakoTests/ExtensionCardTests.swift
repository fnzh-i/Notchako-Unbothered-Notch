#if EXTENSION_HOST
import AppKit
import BrowserLiveAudioContract
import Foundation
import NotchakoExtensionKit
import SwiftUI
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

/// What each card on the Extensions page offers, and that its buttons do what
/// they say. Offscreen only: no window, no companion, no permission prompt.
@MainActor
@Suite struct ExtensionCardTests {
    private let audio = BrowserLiveAudioExtension.identifier

    private func installed(_ host: ExtensionHost, _ backend: RecordingBackend, _ id: ExtensionIdentifier,
                           version: ExtensionVersion = ExtensionVersion(1, 2, 3), summary: String? = "From its manifest.",
                           connected: Bool = false, error: ExtensionError? = nil, failure: Bool = false,
                           permissions: [ExtensionPermission: ExtensionPermissionStatus] = [:]) {
        var report = ExtensionBackendReport(id: id)
        report.installation = .present
        report.installedVersion = version
        report.summary = summary
        report.link = connected ? .connected : .idle
        report.reported = connected ? .ready : nil
        report.isRunning = connected
        report.lastError = error
        report.hasFailure = failure
        report.permissions = permissions
        backend.onStatusChange?(report)
    }

    private func card(_ host: ExtensionHost, _ id: ExtensionIdentifier) throws -> ExtensionCard {
        host.card(for: try #require(host.status(of: id)))
    }

    // MARK: Fields

    @Test func notInstalledShowsTheHostsOwnDescriptionAndNoButtons() throws {
        let (host, _, _) = makeTestHost()
        host.start()
        let card = try card(host, audio)
        #if DIRECT_DISTRIBUTION
        #expect(card.summary == BrowserLiveAudioExtension.descriptor.summary)
        #endif
        #expect(card.version == nil)
        #expect(card.stateLine == "Not installed")
        #expect(card.actions.isEmpty)
        #expect(card.troubleshooting == nil)
    }

    @Test func installedShowsDescriptionVersionAndSettings() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        installed(host, backend, audio)
        let card = try card(host, audio)
        #if DIRECT_DISTRIBUTION
        #expect(card.summary == "From its manifest.")
        #else
        // App Store builds take only the bars from it, so the card says only that.
        #expect(card.summary == "Live music bars that follow the beat.")
        #endif
        #expect(card.version == "Version 1.2.3")
        #expect(card.actions == [.openSettings(title: "Settings…")])
        // The button opens the companion's own window, and only on the click.
        #expect(backend.opened.isEmpty)
        host.perform(.openSettings(title: "Settings…"), for: audio)
        #expect(backend.opened.count == 1)
        #expect(backend.opened.first?.0 == audio)
        #expect(backend.opened.first?.1 == true)
        #expect(backend.userActions == [audio])
    }

    @Test func aManifestWithoutSummaryFallsBackToTheHostsText() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        installed(host, backend, audio, summary: nil)
        #expect(host.status(of: audio)?.summary == BrowserLiveAudioExtension.descriptor.summary)
    }

    @Test func enabledAudioIsNotShownAsReadyBeforeConnection() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        installed(host, backend, audio, connected: false)
        #expect(try card(host, audio).stateLine == "Available · not connected")
        installed(host, backend, audio, connected: true)
        #expect(try card(host, audio).stateLine == "Ready")
    }

    @Test func permissionButtonComesFirstAndAsksOnlyOnClick() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        installed(host, backend, audio, permissions: [.systemAudioCapture: .notDetermined])
        let card = try card(host, audio)
        let hint = ExtensionPermissionHint(permission: .systemAudioCapture, need: .ask)
        #expect(card.actions == [.permission(hint), .openSettings(title: "Settings…")])
        #expect(card.stateLine == "Needs audio access")
        #expect(backend.sent.isEmpty)
        host.perform(.permission(hint), for: audio)
        let asked = backend.sent(ExtensionLifecycleCommand.self, to: audio)
        #expect(asked.map(\.action) == [.requestPermission])
        #expect(asked.first?.permission == .systemAudioCapture)
    }

    // MARK: Troubleshooting

    @Test func troubleshootingExplainsProblemsInPlainWords() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        // Healthy and connected: the state line is enough.
        installed(host, backend, audio, connected: true)
        #expect(try card(host, audio).troubleshooting == nil)
        // Lost without a goodbye.
        var report = ExtensionBackendReport(id: audio)
        report.installation = .present
        report.link = .lost
        report.lastError = .protocolViolation("Too many messages failed validation.")
        backend.onStatusChange?(report)
        let lost = try #require(try card(host, audio).troubleshooting)
        #expect(lost.contains("stopped unexpectedly"))
        #expect(lost.contains("could not use"))
        // A start that failed.
        installed(host, backend, audio, error: .timeout(.launch), failure: true)
        #expect(try card(host, audio).troubleshooting?.contains("took too long") == true)
        // Too old for this Notchako.
        var old = ExtensionBackendReport(id: audio)
        old.installation = .present
        old.compatibility = .updateRequired(.extensionVersionBelowMinimum(ExtensionVersion(2, 0, 0)))
        backend.onStatusChange?(old)
        #expect(try card(host, audio).troubleshooting == "Notchako needs Browser Live Audio 2.0.0 or later. Install the newer version.")
    }

    @Test func untrustedSocketPeerIsShownAsAnotherApp() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        installed(host, backend, audio, error: .untrusted(.unexpectedPeer), failure: true)
        let card = try card(host, audio)
        #expect(card.stateLine == "Error")
        #expect(card.troubleshooting == "Another app is using Browser Live Audio's connection. Quit that app, or reinstall Browser Live Audio.")
        // A bundle that failed its own check reads differently.
        #expect(ExtensionProblem.notTrusted(.teamMismatch).message(for: "X")?.contains("could not verify") == true)
    }

    // MARK: NotchWho

    #if NOTCHWHO_EXTENSION
    private let face = NotchWhoExtension.identifier

    @Test func notchWhoCardOffersTestAndItsWindow() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face)
        installed(host, backend, face, connected: true, permissions: [.camera: .granted])
        backend.emit(NotchWhoStatusEvent(recognitionEnabled: true, modelsReady: true, hasProfile: true, busy: false),
                     from: face)
        #expect(try card(host, face).actions == [.test, .openSettings(title: "Open NotchWho…")])

        // Not set up yet: no test, and the window is where setup happens.
        backend.emit(NotchWhoStatusEvent(recognitionEnabled: true, modelsReady: true, hasProfile: false, busy: false),
                     from: face)
        #expect(try card(host, face).actions == [.openSettings(title: "Set Up…")])
        host.perform(.openSettings(title: "Set Up…"), for: face)
        #expect(backend.sent(ExtensionLifecycleCommand.self, to: face).map(\.action) == [.openSettings])
        #expect(backend.needed[face] == true)

        // Camera never asked: the permission button replaces the test.
        installed(host, backend, face, connected: true, permissions: [.camera: .notDetermined])
        backend.emit(NotchWhoStatusEvent(recognitionEnabled: true, modelsReady: true, hasProfile: true, busy: false),
                     from: face)
        let ask = ExtensionPermissionHint(permission: .camera, need: .ask)
        #expect(try card(host, face).actions == [.permission(ask), .openSettings(title: "Open NotchWho…")])
    }

    @Test func testButtonShowsTheMascotInTheNotch() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face)
        let model = makeTestModel(extensions: host)
        installed(host, backend, face, permissions: [.camera: .granted])
        // Before the first connection nothing says it cannot run.
        #expect(try card(host, face).actions.first == .test)
        #expect(backend.sent.isEmpty)
        host.perform(.test, for: face)
        #expect(backend.sent(NotchWhoCommand.self, to: face).map(\.action) == [.startTest])
        #expect(backend.needed[face] == true)
        #expect(backend.userActions.contains(face))
        // The companion starts, connects and begins its session.
        backend.connect(face)
        let request = ExtensionActivityRequest(kind: .recognition, priority: .urgent, timeToLive: 30)
        backend.emit(request, from: face)
        backend.emit(NotchWhoPhaseEvent(activity: request.id, phase: .searching), from: face)
        #expect(model.state == .peek)
        #expect(model.peekKind == .notchWho(.searching))
        // While it runs, the card offers to stop it.
        #expect(try card(host, face).actions.first == .stopTest)
        host.perform(.stopTest, for: face)
        #expect(backend.sent(NotchWhoCommand.self, to: face).map(\.action) == [.startTest, .cancel])
    }
    #endif

    // MARK: Rendering

    /// Offscreen only. Set NOTCHAKO_PANE_RENDER_DIR to also write the PNG.
    @Test func paneFitsItsTabWithEveryCardFilledIn() throws {
        let (host, backend, _) = makeTestHost()
        host.start()
        for status in host.statuses { host.setEnabled(true, for: status.id) }
        installed(host, backend, audio, error: .untrusted(.unexpectedPeer), failure: true)
        #if NOTCHWHO_EXTENSION
        installed(host, backend, face, error: .rejected(.busy, ""), failure: true,
                  permissions: [.camera: .notDetermined])
        #endif
        let width: CGFloat = 464
        let renderer = ImageRenderer(content: ExtensionsPane(host: host).frame(width: width)
            .fixedSize(horizontal: false, vertical: true).foregroundStyle(.white).background(.black))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        #expect(CGFloat(image.width) == width)
        #expect(CGFloat(image.height) + 62 <= SettingsTab.extensions.bodyHeight) // include settings tabs and insets
        #expect(backend.sent.isEmpty)
        #expect(backend.opened.isEmpty)
        guard let folder = ProcessInfo.processInfo.environment["NOTCHAKO_PANE_RENDER_DIR"] else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("extensions-pane-cards.png") as CFURL
        let destination = try #require(CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

/// Events that fail to decode count against the companion's connection.
@MainActor
@Suite struct ExtensionSchemaTests {
    private let audio = BrowserLiveAudioExtension.identifier

    @Test func malformedEventsAreCountedForTheirSender() {
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: audio)
        host.liveAudio.setActive(true)
        backend.connect(audio)
        backend.emitMalformed(topic: ExtensionActivityRequest.topic, from: audio)
        backend.emitMalformed(topic: ExtensionActivityEnd.topic, from: audio)
        backend.emitMalformed(topic: AudioLevelsEvent.topic, from: audio)
        #expect(backend.schemaFailures == [audio, audio, audio])
        #expect(host.coordinator.activities.isEmpty)
        // A valid one is not counted.
        backend.emit(ExtensionActivityRequest(kind: .visualization, priority: .ambient), from: audio)
        #expect(backend.schemaFailures.count == 3)
        #expect(host.coordinator.activities.count == 1)
        // A request that decodes but breaks its own rules is not let in either.
        backend.emitMalformed(topic: ExtensionActivityRequest.topic, from: audio,
                              body: #"{"id":"\#(UUID().uuidString)","kind":"visualization","priority":0,"timeToLive":9999}"#)
        #expect(backend.schemaFailures.count == 4)
        #expect(host.coordinator.activities.count == 1)
    }

    #if NOTCHWHO_EXTENSION
    @Test func malformedNotchWhoEventsAreCounted() {
        let face = NotchWhoExtension.identifier
        let (host, backend, _) = makeTestHost()
        host.start()
        host.setEnabled(true, for: face)
        backend.connect(face)
        backend.emitMalformed(topic: NotchWhoPhaseEvent.topic, from: face)
        backend.emitMalformed(topic: NotchWhoStatusEvent.topic, from: face)
        #expect(backend.schemaFailures == [face, face])
        #expect(host.notchWho.status == nil)
    }
    #endif

    /// Over a real socket: three bad bodies end the connection (architecture 5.4).
    @Test func threeMalformedEventsDisconnectTheCompanion() async throws {
        let harness = try BackendHarness(sockets: true, realClock: true)
        let descriptor = BrowserLiveAudioExtension.descriptor
        let companion = try harness.install(descriptor, commandTopics: [AudioCaptureCommand.topic])
        let host = harness.host
        host.start()
        host.setEnabled(true, for: audio)
        host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { host.liveAudio.isConnected })
        let server = try #require(companion.current)
        for _ in 0..<3 {
            try server.send(ExtensionEvent(topic: ExtensionActivityRequest.topic, payload: Data(#"{"kind":1}"#.utf8)))
        }
        #expect(await eventually { companion.hostGone.value.count == 1 })
        #expect(await eventually { host.status(of: audio)?.lastError.map(ExtensionProblem.init) == .misbehaved })
        #expect(host.coordinator.activities.isEmpty)
        await harness.tearDown()
    }

    /// The app on disk passes its check, but whatever answers on its socket
    /// does not: the card says another app is using the connection.
    @Test func anotherAppOnTheSocketIsShownOnTheCard() async throws {
        let harness = try BackendHarness(sockets: true, realClock: true)
        let descriptor = BrowserLiveAudioExtension.descriptor
        try harness.install(descriptor, commandTopics: [AudioCaptureCommand.topic])
        harness.inspector.untrustedPeers.value = true
        let host = harness.host
        host.start()
        host.setEnabled(true, for: audio)
        host.liveAudio.setCaptureWanted(true)
        #expect(await eventually { host.status(of: audio)?.lastError == .untrusted(.unexpectedPeer) })
        let status = try #require(host.status(of: audio))
        #expect(status.state == .error)
        #expect(host.card(for: status).troubleshooting?.hasPrefix("Another app is using Browser Live Audio's connection") == true)
        #expect(!host.liveAudio.isConnected)
        await harness.tearDown()
    }
}
#endif
