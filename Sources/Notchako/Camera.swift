import AppKit
import AVFoundation
import SwiftUI

/// Live camera mirror. A lease covers handoff, permission, worker startup,
/// active capture and actual worker shutdown, not just the visible preview.
/// Video is shown on screen only. Nothing is recorded or saved.
@Observable
@MainActor
final class CameraController {
    enum Status { case idle, starting, running, denied, unavailable }

    private(set) var status: Status = .idle
    private(set) var hasCaptureLease = false {
        didSet { if hasCaptureLease != oldValue { onUseChange?(hasCaptureLease) } }
    }
    @ObservationIgnored private let worker: any MirrorCaptureWorker
    @ObservationIgnored private let authorization: () -> AVAuthorizationStatus
    @ObservationIgnored private let requestAccess: (@escaping @Sendable (Bool) -> Void) -> Void
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var captureAllowed = true
    @ObservationIgnored private var handoffRequest: UInt64?
    @ObservationIgnored private var permissionRequest: UInt64?
    @ObservationIgnored private var workerStartRequest: UInt64?
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var stopInFlight = false
    @ObservationIgnored private var stopSequence: UInt64 = 0
    @ObservationIgnored private var stopAcknowledged = false
    @ObservationIgnored private var stopRetry: Task<Void, Never>?
    @ObservationIgnored private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    /// Lease transitions drive companion ownership handoff, if present.
    @ObservationIgnored var onUseChange: ((Bool) -> Void)?
    /// Optional host preflight (for example, a companion's camera stop ACK).
    @ObservationIgnored var beforeCapture: (() async -> Bool)?
    var session: AVCaptureSession { worker.session }

    init(worker: any MirrorCaptureWorker = CameraWorker(),
         authorization: @escaping () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .video) },
         requestAccess: @escaping (@escaping @Sendable (Bool) -> Void) -> Void = {
             AVCaptureDevice.requestAccess(for: .video, completionHandler: $0)
         }) {
        self.worker = worker
        self.authorization = authorization
        self.requestAccess = requestAccess
    }

    /// A wake/unlock only removes a restriction. Capture never starts from it.
    func setCaptureAllowed(_ allowed: Bool) {
        captureAllowed = allowed
        if !allowed { stop() }
    }

    /// The host calls this only for an explicit mirror-open action. A start
    /// while another lease is draining does not queue a background reopen.
    func start() {
        guard captureAllowed, !hasCaptureLease, !stopping else { return }
        generation &+= 1
        let request = generation
        status = .starting
        hasCaptureLease = true
        guard isCurrent(request) else { return }
        if let beforeCapture {
            handoffRequest = request
            Task { @MainActor [weak self] in
                guard let self, self.handoffRequest == request else { return }
                guard self.isCurrent(request) else {
                    self.handoffRequest = nil
                    self.finishStopIfReady()
                    return
                }
                let ready = await beforeCapture()
                guard self.handoffRequest == request else { return }
                self.handoffRequest = nil
                guard self.isCurrent(request) else { self.finishStopIfReady(); return }
                if ready { self.authorize(request: request) }
                else { self.endLease(status: .unavailable) }
            }
        } else {
            authorize(request: request)
        }
    }

    private func isCurrent(_ request: UInt64) -> Bool {
        generation == request && captureAllowed && !stopping && hasCaptureLease
    }

    private func authorize(request: UInt64) {
        guard isCurrent(request) else { return }
        let currentAuthorization = authorization()
        guard isCurrent(request) else { return }
        switch currentAuthorization {
        case .authorized:
            run(request: request)
        case .notDetermined:
            permissionRequest = request
            requestAccess { [weak self] granted in
                Task { @MainActor in
                    guard let self, self.permissionRequest == request else { return }
                    self.permissionRequest = nil
                    guard self.isCurrent(request) else { self.finishStopIfReady(); return }
                    if granted { self.run(request: request) }
                    else { self.endLease(status: .denied) }
                }
            }
        default:
            endLease(status: .denied)
        }
    }

    func stop() { endLease(status: .idle) }

    /// Wait for the existing physical stop ACK rather than enqueueing
    /// overlapping stops. A cancelled OS permission prompt may remain open;
    /// its generation is invalid and the lease stays reserved until it drains,
    /// but it must not hold app quit or edition handoff indefinitely.
    func stopAndWait() async {
        await withCheckedContinuation { continuation in
            stopWaiters.append(continuation)
            stop()
        }
    }

    private func endLease(status finalStatus: Status) {
        generation &+= 1 // close the authorization/start callback gate synchronously
        status = finalStatus
        guard hasCaptureLease || stopping else { resumeWaiters(); return }
        if !stopping {
            stopping = true
            stopAcknowledged = false
        }
        if !stopInFlight && !stopAcknowledged { requestWorkerStop() }
        finishStopIfReady()
    }

    private func requestWorkerStop() {
        stopRetry?.cancel()
        stopRetry = nil
        stopInFlight = true
        stopSequence &+= 1
        let request = stopSequence
        worker.stop { [weak self] stopped in
            Task { @MainActor in
                guard let self, self.stopping, self.stopInFlight, self.stopSequence == request else { return }
                self.stopInFlight = false
                self.stopAcknowledged = stopped
                if stopped {
                    self.finishStopIfReady()
                } else {
                    // Fail closed: neither the companion nor a new mirror may
                    // start while actual shutdown is unconfirmed. Retry slowly.
                    self.status = .unavailable
                    self.stopRetry = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .seconds(1))
                        guard !Task.isCancelled, let self, self.stopping,
                              !self.stopInFlight, !self.stopAcknowledged else { return }
                        self.requestWorkerStop()
                    }
                }
            }
        }
    }

    private func finishStopIfReady() {
        guard stopping, stopAcknowledged else { return }
        // The worker queue is physically stopped, regardless of a delayed UI
        // callback. Quit/handoff may finish even if an OS prompt is unanswered.
        resumeWaiters()
        guard handoffRequest == nil, permissionRequest == nil, workerStartRequest == nil else { return }
        stopping = false
        stopAcknowledged = false
        hasCaptureLease = false
    }

    private func resumeWaiters() {
        let waiters = stopWaiters
        stopWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func run(request: UInt64) {
        guard isCurrent(request) else { return }
        workerStartRequest = request
        worker.start({ [weak self] ok in
            Task { @MainActor in
                guard let self, self.workerStartRequest == request else { return }
                self.workerStartRequest = nil
                guard self.isCurrent(request) else { self.finishStopIfReady(); return }
                if ok { self.status = .running }
                else { self.endLease(status: .unavailable) }
            }
        }, onFailure: { [weak self] in
            Task { @MainActor in
                guard let self, self.isCurrent(request) else { return }
                self.endLease(status: .unavailable)
            }
        })
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Does the slow AVFoundation work on its own serial queue. Successful start
/// means the session is actually running; a successful stop ACK means it is
/// not running and its inputs/pending restart have been removed.
protocol MirrorCaptureWorker: AnyObject {
    var session: AVCaptureSession { get }
    func start(_ done: @escaping @Sendable (Bool) -> Void, onFailure: @escaping @Sendable () -> Void)
    func stop(_ done: @escaping @Sendable (Bool) -> Void)
}

/// Synchronous cancellation fence for work not yet running on the capture
/// queue. Never hold this lock during a blocking AVFoundation operation.
final class CameraRequestFence: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    func advance() -> UInt64 { lock.withLock { generation &+= 1; return generation } }
    func isCurrent(_ request: UInt64) -> Bool { lock.withLock { generation == request } }
}

final class CameraWorker: MirrorCaptureWorker, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "notchako.camera")
    private let fence = CameraRequestFence()
    private var generation: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func start(_ done: @escaping @Sendable (Bool) -> Void,
               onFailure: @escaping @Sendable () -> Void) {
        let queuedRequest = fence.advance()
        queue.async { [self] in
            guard fence.isCurrent(queuedRequest) else { done(false); return }
            generation &+= 1
            let request = generation
            removeObservers()
            session.beginConfiguration()
            session.sessionPreset = .medium // plenty for a small mirror, light on CPU
            session.inputs.forEach(session.removeInput)
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                session.commitConfiguration()
                done(false)
                return
            }
            session.addInput(input)
            session.commitConfiguration()
            guard fence.isCurrent(queuedRequest) else { stopSession(); done(false); return }
            // Watch this session and this exact input, never a different camera.
            let center = NotificationCenter.default
            let events: [(Notification.Name, AnyObject)] = [
                (AVCaptureSession.runtimeErrorNotification, session),
                (AVCaptureSession.wasInterruptedNotification, session),
                (AVCaptureSession.didStopRunningNotification, session),
                (AVCaptureDevice.wasDisconnectedNotification, device)
            ]
            for (event, object) in events {
                observers.append(center.addObserver(forName: event, object: object, queue: nil) { [weak self] _ in
                    self?.queue.async { [weak self] in
                        guard let self, self.generation == request, self.fence.isCurrent(queuedRequest) else { return }
                        self.generation &+= 1
                        self.removeObservers()
                        onFailure()
                        // Cancel AVFoundation's possible automatic restart on
                        // interruption end before the controller's queued ACK.
                        self.stopSession()
                    }
                })
            }
            guard fence.isCurrent(queuedRequest) else {
                removeObservers(); stopSession(); done(false); return
            }
            if !session.isRunning { session.startRunning() }
            // startRunning may block. If cancelled while it was in progress,
            // tear down on this queue before acknowledging the stale start.
            guard fence.isCurrent(queuedRequest) else {
                removeObservers(); stopSession(); done(false); return
            }
            done(session.isRunning)
        }
    }

    func stop(_ done: @escaping @Sendable (Bool) -> Void) {
        _ = fence.advance() // invalidates queued starts before the worker can run them
        queue.async { [self] in
            generation &+= 1
            removeObservers()
            stopSession()
            done(!session.isRunning)
        }
    }

    private func removeObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    private func stopSession() {
        // An interrupted request may be waiting to resume even when the
        // session is not currently running. Explicitly cancel it as well.
        if session.isRunning || !session.inputs.isEmpty {
            session.stopRunning()
        }
        if !session.isRunning && !session.inputs.isEmpty {
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.commitConfiguration()
        }
    }
}

/// Shows the camera feed using Apple's preview layer (GPU-composited, no frame copying).
struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    let isRunning: Bool

    func makeNSView(context: Context) -> PreviewView { PreviewView(session: session) }
    func updateNSView(_ view: PreviewView, context: Context) { view.normalizeMirroring() }
}

final class PreviewView: NSView {
    private let preview: AVCaptureVideoPreviewLayer

    init(session: AVCaptureSession) {
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        preview.videoGravity = .resizeAspectFill
        layer = preview          // layer-hosting view
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    /// Turn off the system's automatic mirroring so our "Mirror image"
    /// setting is the only thing that decides whether the picture is flipped.
    func normalizeMirroring() {
        guard let c = preview.connection, c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = false
    }

    override func layout() {
        super.layout()
        normalizeMirroring()
    }
}
