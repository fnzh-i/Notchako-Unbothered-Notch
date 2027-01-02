#if EXTENSION_HOST && DEBUG
import BrowserLiveAudioContract
import Darwin
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import Testing
@testable import Notchako
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

// End to end: the real backend and the kit's runtime in this process, each
// companion in its own process, talking over a real Unix socket. The
// companions are the headless harnesses from the extensions repository
// (Tools/CompanionHarness), which run the real companion services with fake
// camera, face engine and audio. Only the workspace is replaced: a locator that
// reports the harness and a launcher that starts it with `Process`.
//
// Skipped unless NOTCHAKO_E2E_HARNESS_DIR names a folder with both harness
// executables (Distribution/e2e.sh in the extensions repository builds them).

// MARK: - Harnesses

/// One harness executable and the extension it plays.
private struct E2EHarness: Sendable {
    var executable: String
    var bundleIdentifier: String
    var urlScheme: String

    static let notchWho = E2EHarness(executable: "notchwho-harness", bundleIdentifier: "dev.fnsh.notchwho",
                                     urlScheme: "notchako-notchwho")
    static let liveAudio = E2EHarness(executable: "liveaudio-harness",
                                      bundleIdentifier: BrowserLiveAudioExtension.descriptor.bundleIdentifier,
                                      urlScheme: BrowserLiveAudioExtension.descriptor.urlScheme)

    /// The companion's own manifest, copied next to the executable by e2e.sh.
    var manifestFile: String { "\(executable).manifest.json" }
}

private enum E2E {
    static let harnessVariable = "NOTCHAKO_E2E_HARNESS_DIR"
    /// Optional: where each test's bundles and logs go (default: the temporary folder).
    static let workVariable = "NOTCHAKO_E2E_WORK_DIR"
    /// Optional: keep each test's folder (logs) instead of removing it.
    static let keepVariable = "NOTCHAKO_E2E_KEEP"

    static var harnessFolder: URL? {
        guard let path = ProcessInfo.processInfo.environment[harnessVariable], !path.isEmpty else { return nil }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let both = [E2EHarness.notchWho, .liveAudio].allSatisfy {
            FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent($0.executable).path)
        }
        return both ? folder : nil
    }

    static var isAvailable: Bool { harnessFolder != nil }

    /// Timers on a busy Mac can fire very late; every wait is on a condition with room to spare.
    static let connectTimeout: TimeInterval = 90
    static let exitTimeout: TimeInterval = 90

    /// How long NotchWho stays wanted after a click or a session: the app's own value.
    #if NOTCHWHO_EXTENSION
    static let grace = NotchWhoExtensionClient.defaultGrace
    #else
    static let grace: TimeInterval = 10
    #endif
}

/// Polls `condition` on the main actor until it holds or `timeout` passes.
@MainActor
@discardableResult
private func waitUntil(_ timeout: TimeInterval = E2E.connectTimeout, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return condition()
}

/// Lets real time pass, for checks that something did not happen.
@MainActor
private func pause(_ seconds: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
}

/// A value shared with the launcher's background callbacks.
private final class E2EBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}

// MARK: - The replaced workspace

/// Launch Services, as a table of the harness bundles this test installed.
private final class E2ELocator: ExtensionLocating, @unchecked Sendable {
    let apps = E2EBox<[String: URL]>([:])
    let asked = E2EBox<[String]>([])

    func applicationURL(forBundleIdentifier bundleIdentifier: String) async -> URL? {
        asked.mutate { $0.append(bundleIdentifier) }
        return apps.value[bundleIdentifier]
    }
}

/// NSWorkspace notifications, sent by the launcher when a harness starts or
/// ends, and by the test for sleep and wake.
@MainActor
private final class E2EWorkspace: ExtensionWorkspaceWatching {
    private var handler: (@MainActor (ExtensionWorkspaceEvent) -> Void)?
    var running: [String: Int] = [:]

    func startWatching(_ handler: @escaping @MainActor (ExtensionWorkspaceEvent) -> Void) { self.handler = handler }
    func stopWatching() { handler = nil }
    func isRunning(bundleIdentifier: String) -> Bool { running[bundleIdentifier, default: 0] > 0 }

    func send(_ event: ExtensionWorkspaceEvent) {
        switch event {
        case .launched(let id): running[id, default: 0] += 1
        case .terminated(let id): running[id] = max(0, running[id, default: 0] - 1)
        case .willSleep, .didWake: break
        }
        handler?(event)
    }
}

/// One harness process the launcher started.
private final class E2ELaunch: @unchecked Sendable {
    let bundleIdentifier: String
    let url: URL?
    let activates: Bool
    let process: Process
    let log: URL
    private let exit = E2EBox<Int32?>(nil)

    init(bundleIdentifier: String, url: URL?, activates: Bool, process: Process, log: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.url = url
        self.activates = activates
        self.process = process
        self.log = log
    }

    var pid: pid_t { process.processIdentifier }
    var exitStatus: Int32? { exit.value }
    var hasExited: Bool { exit.value != nil }
    var output: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    func ended(_ status: Int32) { exit.value = status }
}

/// Starts a harness the way Launch Services would start the app: the
/// executable inside the checked bundle, with the URL as its argument. Uses
/// `Process`, never `NSWorkspace`.
private final class E2EProcessOpener: ExtensionAppOpening, @unchecked Sendable {
    let socketDirectory: URL
    let logFolder: URL
    /// Extra arguments for every start of one bundle identifier.
    let arguments = E2EBox<[String: [String]]>([:])
    let launches = E2EBox<[E2ELaunch]>([])
    private let notify: @Sendable (ExtensionWorkspaceEvent) -> Void

    init(socketDirectory: URL, logFolder: URL, notify: @escaping @Sendable (ExtensionWorkspaceEvent) -> Void) {
        self.socketDirectory = socketDirectory
        self.logFolder = logFolder
        self.notify = notify
    }

    func open(_ url: URL?, withApplicationAt application: URL, activates: Bool) async throws {
        try start(application, url: url, activates: activates)
    }

    @discardableResult
    func start(_ application: URL, url: URL?, activates: Bool) throws -> E2ELaunch {
        let info = application.appendingPathComponent("Contents/Info.plist")
        guard let plist = NSDictionary(contentsOf: info), let executable = plist["CFBundleExecutable"] as? String,
              let identifier = plist["CFBundleIdentifier"] as? String else {
            throw ExtensionError.launchFailed("Not a harness bundle.")
        }
        let process = Process()
        process.executableURL = application.appendingPathComponent("Contents/MacOS/\(executable)")
        process.arguments = (url.map { [$0.absoluteString] } ?? []) + (arguments.value[identifier] ?? [])
        let environment = ProcessInfo.processInfo.environment
        process.environment = [
            "NOTCHAKO_EXTENSION_IPC_DIR": socketDirectory.path,
            "PATH": "/usr/bin:/bin",
            "HOME": environment["HOME"] ?? NSHomeDirectory(),
            "TMPDIR": environment["TMPDIR"] ?? NSTemporaryDirectory(),
        ]
        let log = logFolder.appendingPathComponent("\(executable)-\(UUID().uuidString.prefix(6)).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        let launch = E2ELaunch(bundleIdentifier: identifier, url: url, activates: activates, process: process, log: log)
        let notify = notify
        process.terminationHandler = { finished in
            launch.ended(finished.terminationStatus)
            notify(.terminated(bundleIdentifier: identifier))
        }
        try process.run()
        launches.mutate { $0.append(launch) }
        notify(.launched(bundleIdentifier: identifier))
        return launch
    }

    func launches(of harness: E2EHarness) -> [E2ELaunch] {
        launches.value.filter { $0.bundleIdentifier == harness.bundleIdentifier }
    }

    var running: [E2ELaunch] { launches.value.filter { !$0.hasExited } }
}

// MARK: - One test's world

/// The host as the app builds it, with the real backend, the development
/// trust policy and real sockets, and the workspace replaced.
@MainActor
private final class E2EWorld {
    let folder: URL
    let socketDirectory: URL
    /// A short link to `folder`, when its own path is too long for a socket address.
    private let link: URL?
    let locator: E2ELocator
    let workspace: E2EWorkspace
    let opener: E2EProcessOpener
    let backend: RuntimeExtensionBackend
    let host: ExtensionHost
    private let defaults: UserDefaults
    private let suite: String
    private let idleDelay: TimeInterval
    /// Signing identifier of this test process, which the harnesses must accept as Notchako.
    private let runner: String?
    /// Socket files still there once every harness had ended, before the folder was removed.
    private(set) var leftoverSockets: [String] = []

    init(idleDelay: TimeInterval = 2, sessionGrace: TimeInterval = E2E.grace) throws {
        let base = ProcessInfo.processInfo.environment[E2E.workVariable].flatMap { $0.isEmpty ? nil : $0 }
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        folder = base.appendingPathComponent("e2e-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // `sun_path` holds 104 bytes; a deep work folder is reached through a short link.
        let sockets = folder.appendingPathComponent("ipc", isDirectory: true)
        if sockets.path.utf8.count + 8 < 100 {
            link = nil
            socketDirectory = sockets
        } else {
            let short = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("nke-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createSymbolicLink(at: short, withDestinationURL: folder)
            link = short
            socketDirectory = short.appendingPathComponent("ipc", isDirectory: true)
        }
        self.idleDelay = idleDelay
        runner = (try? ExtensionSecurityInspector().identityOfCurrentProcess())?.bundleIdentifier

        let locator = E2ELocator()
        let workspace = E2EWorkspace()
        self.locator = locator
        self.workspace = workspace
        opener = E2EProcessOpener(socketDirectory: socketDirectory, logFolder: folder) { event in
            Task { @MainActor in workspace.send(event) }
        }
        suite = "notchako.tests.e2e.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        let directory = socketDirectory
        let environment = ExtensionBackendEnvironment(
            host: ExtensionHostIdentity(bundleIdentifier: ExtensionHost.hostBundleIdentifier,
                                        version: ExtensionVersion(AppInfo.version) ?? ExtensionVersion(1)),
            validator: ExtensionSecurityValidator(policy: .development()),
            locator: locator, opener: opener, workspace: workspace,
            socketDirectory: { directory }, eventTopics: { ExtensionHost.eventTopics(for: $0) })
        backend = RuntimeExtensionBackend(environment: environment)
        host = ExtensionHost(backend: backend, preferences: ExtensionPreferenceStore(defaults: defaults),
                             sessionGrace: sessionGrace, reveal: { _ in })
    }

    /// Puts a harness where Launch Services would find the app: a bundle with
    /// the companion's identifier, manifest and an ad-hoc signature, so the
    /// real signature checks see the right identifier on disk and in the process.
    @discardableResult
    func install(_ harness: E2EHarness, extraArguments: [String] = []) throws -> URL {
        let source = try #require(E2E.harnessFolder)
        let bundle = folder.appendingPathComponent("\(harness.executable).bundle", isDirectory: true)
        let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
        let executables = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source.appendingPathComponent(harness.executable),
                                         to: executables.appendingPathComponent(harness.executable))
        try FileManager.default.copyItem(at: source.appendingPathComponent(harness.manifestFile),
                                         to: resources.appendingPathComponent(ExtensionManifest.fileName))
        let info: NSDictionary = [
            "CFBundleIdentifier": harness.bundleIdentifier,
            "CFBundleExecutable": harness.executable,
            "CFBundlePackageType": "BNDL",
            "CFBundleURLTypes": [["CFBundleURLSchemes": [harness.urlScheme]]],
        ]
        try info.write(to: contents.appendingPathComponent("Info.plist"))
        try Self.signAdHoc(bundle, identifier: harness.bundleIdentifier)

        var arguments = ["--idle-delay", String(idleDelay)]
        if let runner { arguments += ["--allow-host", runner] }
        opener.arguments.mutate { $0[harness.bundleIdentifier] = arguments + extraArguments }
        locator.apps.mutate { $0[harness.bundleIdentifier] = bundle }
        return bundle
    }

    private static func signAdHoc(_ bundle: URL, identifier: String) throws {
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--force", "--sign", "-", "--identifier", identifier, bundle.path]
        codesign.standardOutput = FileHandle.nullDevice
        codesign.standardError = FileHandle.nullDevice
        try codesign.run()
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else { throw ExtensionError.launchFailed("codesign failed for \(identifier).") }
    }

    /// Every report the backend gave the host, and every connection end it announced, in order.
    private(set) var reports: [ExtensionBackendReport] = []
    private(set) var disconnects: [ExtensionIdentifier] = []

    /// Starts the host and listens in on what the backend tells it.
    func start() {
        host.start()
        let report = backend.onStatusChange
        let disconnect = backend.onDisconnect
        backend.onStatusChange = { [weak self] in
            self?.reports.append($0)
            report?($0)
        }
        backend.onDisconnect = { [weak self] in
            self?.disconnects.append($0)
            disconnect?($0)
        }
    }

    // MARK: Reading the outcome

    func status(_ id: ExtensionIdentifier) -> ExtensionStatus? { host.status(of: id) }
    func launches(_ harness: E2EHarness) -> [E2ELaunch] { opener.launches(of: harness) }
    func output(_ harness: E2EHarness) -> String { launches(harness).map(\.output).joined() }

    var socketFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: socketDirectory.path)) ?? []).filter { $0.hasSuffix(".sock") }
    }

    /// Starts a copy by hand, the way a double-click would: no URL.
    func startByHand(_ harness: E2EHarness) throws -> E2ELaunch {
        let bundle = try #require(locator.apps.value[harness.bundleIdentifier])
        return try opener.start(bundle, url: nil, activates: true)
    }

    // MARK: Cleaning up

    /// Says goodbye like a quitting Notchako, then makes sure no harness and
    /// no socket file outlives the test, whatever happened in it.
    func tearDown() async {
        await host.stopAndWait()
        await waitUntil(10) { opener.running.isEmpty }
        for launch in opener.running { kill(launch.pid, SIGTERM) }
        await waitUntil(10) { opener.running.isEmpty }
        for launch in opener.running { kill(launch.pid, SIGKILL) }
        await waitUntil(10) { opener.running.isEmpty }
        leftoverSockets = socketFiles
        if let link { try? FileManager.default.removeItem(at: link) }
        try? FileManager.default.removeItem(at: socketDirectory.resolvingSymlinksInPath())
        if ProcessInfo.processInfo.environment[E2E.keepVariable] == nil {
            try? FileManager.default.removeItem(at: folder)
        }
        defaults.removePersistentDomain(forName: suite)
    }
}

/// Runs `body` in a fresh world and always cleans it up, also when the body throws.
@MainActor
private func inWorld(idleDelay: TimeInterval = 2, sessionGrace: TimeInterval = E2E.grace,
                     _ body: (E2EWorld) async throws -> Void) async throws {
    let world = try E2EWorld(idleDelay: idleDelay, sessionGrace: sessionGrace)
    do {
        try await body(world)
    } catch {
        await world.tearDown()
        throw error
    }
    await world.tearDown()
    #expect(world.opener.running.isEmpty, "a harness outlived its test")
    #expect(world.leftoverSockets.isEmpty, "a socket file outlived its test")
}

// MARK: - Tests

@MainActor
@Suite(.serialized, .enabled(if: E2E.isAvailable, "Set NOTCHAKO_E2E_HARNESS_DIR (see Distribution/e2e.sh)"))
struct ExtensionEndToEndTests {
    private let audio = BrowserLiveAudioExtension.descriptor
    private let audioHarness = E2EHarness.liveAudio

    /// Turns Browser Live Audio on and asks for levels (and, in Direct, now
    /// playing), then waits for the first levels and the visualization activity.
    private func connectAudio(_ world: E2EWorld, shown: E2EBox<[NowPlayingInfo?]> = E2EBox([])) async throws {
        let host = world.host
        world.start()
        try #require(await waitUntil { world.status(audio.id)?.lifecycle.installation == .present })
        host.setEnabled(true, for: audio.id)
        #if DIRECT_DISTRIBUTION
        host.liveAudio.start { info, _ in shown.mutate { $0.append(info) } }
        #endif
        host.liveAudio.setCaptureWanted(true)
        try #require(await waitUntil { host.liveAudio.isConnected }, "never connected:\n\(world.output(audioHarness))")
        try #require(await waitUntil {
            host.presentedActivity?.kind == .visualization && host.liveAudio.snapshot().live
        }, "no levels:\n\(world.output(audioHarness))")
    }

    // (a)
    @Test func withNothingInstalledNothingStarts() async throws {
        try await inWorld { world in
            let host = world.host
            world.start()
            for status in host.statuses { host.setEnabled(true, for: status.id) }
            #if DIRECT_DISTRIBUTION
            host.liveAudio.start { _, _ in }
            #endif
            host.liveAudio.setCaptureWanted(true)
            #if NOTCHWHO_EXTENSION
            host.startTest()
            #endif
            #expect(await waitUntil { Set(world.locator.asked.value) == Set(ExtensionHost.approvedDescriptors.map(\.bundleIdentifier)) })
            await pause(2)
            #expect(world.opener.launches.value.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: world.socketDirectory.path))
            #expect(host.statuses.allSatisfy { $0.state == .notInstalled })
            #expect(host.presentedActivity == nil)
            #expect(!host.liveAudio.isConnected)
        }
    }

    // (c)
    @Test func liveAudioLevelsNowPlayingAndBars() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(audioHarness)
            world.start()
            #expect(await waitUntil { world.status(audio.id)?.state == .installed })
            host.setEnabled(true, for: audio.id)
            await pause(1)
            // Turning it on starts nothing by itself.
            #expect(world.launches(audioHarness).isEmpty)

            let shown = E2EBox<[NowPlayingInfo?]>([])
            try await connectAudio(world, shown: shown)
            let launch = try #require(world.launches(audioHarness).first)
            #expect(world.launches(audioHarness).count == 1)
            #expect(launch.url?.absoluteString == "notchako-liveaudio://background")
            #expect(!launch.activates)

            #if DIRECT_DISTRIBUTION
            #expect(await waitUntil { shown.value.last??.title == "Synthetic Song" })
            #expect(await waitUntil { host.liveAudioPlayingApplication == "com.apple.Safari" })
            #endif
            #expect(await waitUntil { world.status(audio.id)?.state == .active })
            #expect(host.liveAudioIsCapturing)
            let presented = try #require(host.presentedActivity)
            #expect(presented.owner == audio.id)
            #expect(presented.priority == .ambient)
            #expect(host.liveAudio.snapshot().levels.contains { $0 > 0 })

            // Nothing wants it any more: goodbye, and it quits after its idle delay.
            #if !DIRECT_DISTRIBUTION
            // The App Store edition keeps its own now playing: nothing the
            // companion knows about other apps reached the host.
            #expect(shown.value.isEmpty)
            #endif
            host.liveAudio.setCaptureWanted(false)
            #if DIRECT_DISTRIBUTION
            host.liveAudio.stop()
            #endif
            #expect(await waitUntil { host.presentedActivity == nil })
            #expect(await waitUntil(E2E.exitTimeout) { launch.hasExited })
            #expect(launch.exitStatus == 0)
            #expect(launch.output.contains("quit-requested"))
            #expect(world.status(audio.id)?.lifecycle.link != .connected)
            #expect(world.launches(audioHarness).count == 1)
        }
    }

    // (d)
    @Test func sleepRevokesCaptureUntilFreshIntent() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(audioHarness)
            try await connectAudio(world)
            let launch = try #require(world.launches(audioHarness).first)

            world.workspace.send(.willSleep)
            #expect(await waitUntil { host.presentedActivity == nil })
            #expect(await waitUntil { !host.liveAudio.snapshot().live })
            #expect(!host.liveAudio.captureWanted)
            #expect(await waitUntil { launch.output.contains("capture state=stopped") || launch.hasExited })

            world.workspace.send(.didWake)
            #expect(!host.liveAudio.captureWanted)
            #expect(!host.liveAudio.snapshot().live)
            // A fresh explicit request can restore synthetic fixture capture;
            // no old activity or subscription command is replayed.
            host.liveAudio.setCaptureWanted(true)
            #expect(await waitUntil { host.presentedActivity?.kind == .visualization && host.liveAudio.snapshot().live },
                    "\(launch.output)")
        }
    }

    // (e)
    @Test func companionQuitByTheUserIsNotStartedAgainUntilTheUserActs() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(audioHarness)
            try await connectAudio(world)
            let launch = try #require(world.launches(audioHarness).first)

            // What the app's Quit menu does: goodbye `shutdown`, socket removed.
            kill(launch.pid, SIGTERM)
            #expect(await waitUntil(E2E.exitTimeout) { launch.hasExited })
            #expect(launch.exitStatus == 0)
            #expect(await waitUntil { world.status(audio.id)?.quitByUser == true })
            #expect(world.status(audio.id)?.troubleshooting == .ready(running: false, quitByUser: true))
            #expect(host.presentedActivity == nil)
            #expect(!host.liveAudio.isConnected)
            #expect(world.socketFiles.isEmpty)

            // Still wanted, but not started again on its own.
            await pause(5)
            #expect(world.launches(audioHarness).count == 1)

            // Turning it off and on is the user acting.
            host.setEnabled(false, for: audio.id)
            host.setEnabled(true, for: audio.id)
            #expect(await waitUntil { world.launches(audioHarness).count == 2 })
            #expect(await waitUntil { host.liveAudio.isConnected })
            #expect(world.status(audio.id)?.quitByUser == false)
        }
    }

    // (f)
    @Test func killedCompanionIsNoticedAndStartedAgainWhileWanted() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(audioHarness)
            try await connectAudio(world)
            let first = try #require(world.launches(audioHarness).first)

            kill(first.pid, SIGKILL)
            // Everything it showed goes at once.
            #expect(await waitUntil { first.hasExited && !host.liveAudio.isConnected && host.presentedActivity == nil })
            #expect(first.exitStatus == SIGKILL)
            // Noticed: the connection's end was announced and the page was told it was lost.
            #expect(world.disconnects.contains(audio.id))
            #expect(world.reports.contains { $0.id == audio.id && $0.link == .lost && $0.lastError != nil },
                    "\(world.reports.filter { $0.id == audio.id }.map(\.link))")

            // Still wanted: it is started again and reconnected.
            #expect(await waitUntil { world.launches(audioHarness).count >= 2 && host.liveAudio.isConnected })
            #expect(await waitUntil { host.presentedActivity?.kind == .visualization && host.liveAudio.snapshot().live })
            #expect(world.launches(audioHarness).count == 2)
        }
    }

    // (g)
    @Test func turningLiveAudioOffSaysGoodbyeAndTheCompanionQuits() async throws {
        // A long idle delay, so a quick exit can only come from the goodbye.
        try await inWorld(idleDelay: 120) { world in
            let host = world.host
            try world.install(audioHarness)
            try await connectAudio(world)
            let launch = try #require(world.launches(audioHarness).first)

            host.setEnabled(false, for: audio.id)
            #expect(world.status(audio.id)?.state == .disabled)
            #expect(host.presentedActivity == nil)
            #expect(await waitUntil(60) { launch.hasExited }, "\(launch.output)")
            #expect(launch.exitStatus == 0)
            #expect(launch.output.contains("quit-requested"))
            await pause(3)
            #expect(world.launches(audioHarness).count == 1)
            #expect(world.status(audio.id)?.state == .disabled)
            #expect(world.socketFiles.isEmpty)
        }
    }

    // Architecture section 9: the socket is the lock.
    @Test func aSecondCopyFindsTheSocketAndQuits() async throws {
        try await inWorld { world in
            try world.install(audioHarness)
            try await connectAudio(world)
            let second = try world.startByHand(audioHarness)
            #expect(await waitUntil(E2E.exitTimeout) { second.hasExited })
            #expect(second.exitStatus == 3)
            #expect(second.output.contains("could-not-listen problem=anotherCopyIsRunning"))
            // The first copy keeps serving Notchako.
            await pause(1)
            #expect(world.host.liveAudio.isConnected)
            #expect(world.launches(audioHarness).first?.hasExited == false)
        }
    }

    // (i)
    @Test(arguments: ["frame", "schema", "kind"])
    func aCompanionThatBreaksTheProtocolIsCutOff(fault: String) async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(audioHarness, extraArguments: ["--misbehave", fault])
            world.start()
            try #require(await waitUntil { world.status(audio.id)?.state == .installed })
            host.setEnabled(true, for: audio.id)
            host.liveAudio.setCaptureWanted(true)
            var states: [ExtensionTroubleshooting] = []
            #expect(await waitUntil {
                if let state = world.status(audio.id)?.troubleshooting, states.last != state { states.append(state) }
                return states.contains(.disconnected(.misbehaved))
            }, "states: \(states)\n\(world.output(audioHarness))")
            // Stop the session's reconnects before looking at the first copy.
            host.setEnabled(false, for: audio.id)
            let first = try #require(world.launches(audioHarness).first)
            #expect(await waitUntil(E2E.exitTimeout) { first.hasExited })
            #expect(first.output.contains("fault-sent fault=\(fault)"))
            #expect(first.output.contains("host-closed"))
            #expect(host.presentedActivity == nil)
            #expect(!host.liveAudio.isConnected)
        }
    }

    #if NOTCHWHO_EXTENSION
    private let face = NotchWhoExtension.descriptor
    private let faceHarness = E2EHarness.notchWho

    // (b)
    @Test func notchWhoTestRunsThroughTheCompanion() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(faceHarness)
            world.start()
            try #require(await waitUntil { world.status(face.id)?.state == .installed })
            host.setEnabled(true, for: face.id)
            await pause(1)
            #expect(world.launches(faceHarness).isEmpty)

            var phases: [NotchWhoPhase] = []
            var presented: [ExtensionActivityKind?] = []
            host.notchWho.onPhaseChange = { phase in
                phases.append(phase)
                presented.append(host.presentedActivity?.kind)
            }
            host.startTest()
            #expect(await waitUntil { world.status(face.id)?.lifecycle.link == .connected },
                    "\(world.output(faceHarness))")
            #expect(await waitUntil { phases.last == .idle }, "phases: \(phases)\n\(world.output(faceHarness))")

            let launch = try #require(world.launches(faceHarness).first)
            #expect(world.launches(faceHarness).count == 1)
            #expect(launch.url?.absoluteString == "notchako-notchwho://background")
            #expect(!launch.activates)
            #expect(phases == [.initializing, .searching, .faceDetected, .verifying, .recognized, .idle])
            #expect(phases.map(\.expression) == [.sleepy, .searching, .attentive, .thinking, .recognized, .hidden])
            // The recognition activity was on screen for every phase of the session, then ended.
            #expect(presented.dropLast().allSatisfy { $0 == .recognition })
            #expect(await waitUntil { host.presentedActivity == nil })
            #expect(host.notchWhoStatus?.hasProfile == true)
            #expect(launch.output.contains("test-started"))

            // After the grace period nothing needs it: goodbye, then it quits after its idle delay.
            #expect(await waitUntil(E2E.exitTimeout) { launch.hasExited }, "\(launch.output)")
            #expect(launch.exitStatus == 0)
            #expect(launch.output.contains("quit-requested"))
            #expect(world.launches(faceHarness).count == 1)
            #expect(world.status(face.id)?.lifecycle.link != .connected)
        }
    }

    // Lead note: NotchWho ignores a test until the camera was asked for once, from a click.
    @Test func notchWhoAsksForTheCameraOnlyAfterAClick() async throws {
        // A long grace keeps the one connection for the whole test.
        try await inWorld(sessionGrace: 60) { world in
            let host = world.host
            try world.install(faceHarness, extraArguments: ["--camera", "notDetermined"])
            world.start()
            try #require(await waitUntil { world.status(face.id)?.state == .installed })
            host.setEnabled(true, for: face.id)
            var phases: [NotchWhoPhase] = []
            host.notchWho.onPhaseChange = { phases.append($0) }
            host.startTest()
            #expect(await waitUntil { world.status(face.id)?.permissions[.camera] == .notDetermined })
            await pause(2)
            #expect(phases.isEmpty)
            #expect(!world.output(faceHarness).contains("test-started"))
            #expect(!world.output(faceHarness).contains("camera-requested"))

            host.requestPermission(.camera, for: face.id)
            #expect(await waitUntil { world.output(faceHarness).contains("camera-requested") })
            #expect(await waitUntil { world.status(face.id)?.permissions[.camera] == .granted })
            host.startTest()
            #expect(await waitUntil { phases.last == .idle && phases.contains(.recognized) }, "phases: \(phases)")
        }
    }

    // (g) for NotchWho
    @Test func turningNotchWhoOffSaysGoodbyeAndTheCompanionQuits() async throws {
        try await inWorld(idleDelay: 120, sessionGrace: 120) { world in
            let host = world.host
            try world.install(faceHarness)
            world.start()
            try #require(await waitUntil { world.status(face.id)?.state == .installed })
            host.setEnabled(true, for: face.id)
            var phases: [NotchWhoPhase] = []
            host.notchWho.onPhaseChange = { phases.append($0) }
            host.startTest()
            #expect(await waitUntil { phases.last == .idle })
            let launch = try #require(world.launches(faceHarness).first)
            // Still connected in its grace period; turning it off ends it now.
            #expect(world.status(face.id)?.lifecycle.link == .connected)
            host.setEnabled(false, for: face.id)
            #expect(await waitUntil(60) { launch.hasExited }, "\(launch.output)")
            #expect(launch.exitStatus == 0)
            #expect(world.status(face.id)?.state == .disabled)
            await pause(2)
            #expect(world.launches(faceHarness).count == 1)
        }
    }

    // (h)
    @Test func onlyLiveAudioInstalled() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(audioHarness)
            world.start()
            host.setEnabled(true, for: face.id)
            host.startTest()
            try await connectAudio(world)
            #expect(world.status(face.id)?.state == .notInstalled)
            #expect(world.launches(faceHarness).isEmpty)
            #expect(world.opener.launches.value.allSatisfy { $0.bundleIdentifier == audio.bundleIdentifier })
            #expect(!world.socketFiles.contains("\(face.socketName).sock"))
        }
    }

    // (h)
    @Test func onlyNotchWhoInstalled() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(faceHarness)
            world.start()
            try #require(await waitUntil { world.status(face.id)?.state == .installed })
            host.setEnabled(true, for: face.id)
            host.setEnabled(true, for: audio.id)
            #if DIRECT_DISTRIBUTION
            host.liveAudio.start { _, _ in }
            #endif
            host.liveAudio.setCaptureWanted(true)
            var phases: [NotchWhoPhase] = []
            host.notchWho.onPhaseChange = { phases.append($0) }
            host.startTest()
            #expect(await waitUntil { phases.last == .idle && phases.contains(.recognized) }, "phases: \(phases)")
            #expect(world.status(audio.id)?.state == .notInstalled)
            #expect(world.launches(audioHarness).isEmpty)
            #expect(!host.liveAudio.isConnected)
            #expect(!world.socketFiles.contains("\(audio.socketName).sock"))
        }
    }
    #else
    // (h) in an App Store build with companions: NotchWho is never offered,
    // even when an app with its identifier is installed.
    @Test func notchWhoIsNeverOfferedHere() async throws {
        try await inWorld { world in
            let host = world.host
            try world.install(.notchWho)
            try world.install(audioHarness)
            #expect(!ExtensionHost.approvedDescriptors.contains { $0.bundleIdentifier == E2EHarness.notchWho.bundleIdentifier })
            try await connectAudio(world)
            #expect(host.statuses.map(\.id) == [audio.id])
            #expect(!world.locator.asked.value.contains(E2EHarness.notchWho.bundleIdentifier))
            #expect(world.launches(.notchWho).isEmpty)
            #expect(world.socketFiles == ["\(audio.socketName).sock"])
        }
    }
    #endif
}
#endif
