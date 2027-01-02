import AVFoundation
import Foundation
import Testing
@testable import Notchako

/// Fake only: no capture configuration, permission call, or actual device.
private final class FakeMirrorWorker: MirrorCaptureWorker {
    let session = AVCaptureSession()
    var starts: [@Sendable (Bool) -> Void] = []
    var failures: [@Sendable () -> Void] = []
    var stops: [@Sendable (Bool) -> Void] = []
    func start(_ done: @escaping @Sendable (Bool) -> Void, onFailure: @escaping @Sendable () -> Void) {
        starts.append(done)
        failures.append(onFailure)
    }
    func stop(_ done: @escaping @Sendable (Bool) -> Void) { stops.append(done) }
}

private final class PermissionReply: @unchecked Sendable {
    var callback: (@Sendable (Bool) -> Void)?
}

@MainActor
@Suite struct CameraLifecycleTests {
    private func settle(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(condition())
    }

    @Test func latePermissionDoesNotRestartClosedMirrorOrReleaseLeaseEarly() async {
        let worker = FakeMirrorWorker()
        let reply = PermissionReply()
        let camera = CameraController(worker: worker, authorization: { .notDetermined },
                                      requestAccess: { reply.callback = $0 })
        var leaseEvents: [Bool] = []
        camera.onUseChange = { leaseEvents.append($0) }
        camera.start()
        #expect(reply.callback != nil)
        #expect(camera.hasCaptureLease && camera.status == .starting)
        camera.setCaptureAllowed(false)
        #expect(camera.status == .idle && camera.hasCaptureLease)
        #expect(worker.stops.count == 1)
        var stopped = false
        let shutdown = Task { @MainActor in await camera.stopAndWait(); stopped = true }
        worker.stops[0](true)
        await shutdown.value
        #expect(stopped && camera.hasCaptureLease) // quit can finish, reservation still held
        camera.setCaptureAllowed(true)
        camera.start() // the old OS prompt is still outstanding
        #expect(camera.hasCaptureLease && worker.starts.isEmpty)
        reply.callback?(true)
        await settle { !camera.hasCaptureLease }
        #expect(camera.status == .idle && worker.starts.isEmpty)
        #expect(leaseEvents == [true, false])
    }

    @Test func oldStartCallbackCannotCompleteNewRequest() async {
        let worker = FakeMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .authorized })
        camera.start()
        #expect(worker.starts.count == 1)
        camera.stop()
        #expect(camera.hasCaptureLease && camera.status == .idle)
        worker.stops[0](true) // ACK delivered before stale start callback in this fake
        camera.start()
        #expect(worker.starts.count == 1)
        worker.starts[0](true)
        await settle { !camera.hasCaptureLease }
        camera.start() // fresh explicit reopen, after confirmed prior shutdown
        #expect(worker.starts.count == 2)
        worker.starts[0](true)
        worker.failures[0]()
        for _ in 0..<5 { await Task.yield() }
        #expect(camera.status == .starting)
        worker.starts[1](true)
        await settle { camera.status == .running }
        camera.stop()
        worker.stops[1](true)
        await settle { !camera.hasCaptureLease }
    }

    @Test func deniedCameraNeverStartsWorker() async {
        let worker = FakeMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .denied })
        camera.start()
        #expect(camera.status == .denied && worker.starts.isEmpty)
        #expect(camera.hasCaptureLease && worker.stops.count == 1)
        worker.stops[0](true)
        await settle { !camera.hasCaptureLease }
        #expect(camera.status == .denied)
    }

    @Test func shutdownAcknowledgmentCoalescesWaitersAndBlocksReopen() async {
        let worker = FakeMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .authorized })
        camera.start()
        worker.starts[0](true)
        await settle { camera.status == .running }
        var completed = 0
        let first = Task { @MainActor in await camera.stopAndWait(); completed += 1 }
        let second = Task { @MainActor in await camera.stopAndWait(); completed += 1 }
        await settle { worker.stops.count == 1 }
        camera.stop()
        camera.start()
        #expect(camera.hasCaptureLease && worker.starts.count == 1 && completed == 0)
        worker.stops[0](true)
        await first.value
        await second.value
        #expect(completed == 2 && !camera.hasCaptureLease && worker.stops.count == 1)
    }

    @Test func unconfirmedStopFailsClosedAndStaleAcknowledgmentCannotReleaseNewLease() async {
        let worker = FakeMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .authorized })
        camera.start()
        worker.starts[0](true)
        await settle { camera.status == .running }
        camera.stop()
        worker.stops[0](false)
        await settle { camera.status == .unavailable }
        #expect(camera.hasCaptureLease)
        camera.stop() // explicit retry coalesces with the scheduled safety retry
        #expect(worker.stops.count == 2)
        worker.stops[0](true) // stale duplicate is not the actual retry ACK
        for _ in 0..<5 { await Task.yield() }
        #expect(camera.hasCaptureLease)
        worker.stops[1](true)
        await settle { !camera.hasCaptureLease }
        camera.start()
        worker.starts[1](true)
        await settle { camera.status == .running }
        camera.stop()
        worker.stops[1](true) // duplicate from previous lease
        for _ in 0..<5 { await Task.yield() }
        #expect(camera.hasCaptureLease)
        worker.stops[2](true)
        await settle { !camera.hasCaptureLease }
    }

    @Test func startFailureAndInterruptionDoNotAutomaticallyRestart() async {
        let worker = FakeMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .authorized })
        camera.start()
        worker.starts[0](false)
        await settle { camera.status == .unavailable && worker.stops.count == 1 }
        #expect(camera.hasCaptureLease)
        worker.stops[0](true)
        await settle { !camera.hasCaptureLease }
        camera.setCaptureAllowed(true)
        #expect(worker.starts.count == 1)
        camera.start()
        worker.starts[1](true)
        await settle { camera.status == .running }
        worker.failures[1]() // runtime error, interruption, disconnect or external stop
        await settle { camera.status == .unavailable && worker.stops.count == 2 }
        #expect(camera.hasCaptureLease)
        worker.stops[1](true)
        await settle { !camera.hasCaptureLease }
        worker.failures[1]()
        camera.setCaptureAllowed(true)
        for _ in 0..<5 { await Task.yield() }
        #expect(camera.status == .unavailable && worker.starts.count == 2)
    }

    @Test func privacyBlockBeforeHandoffCompletesPreventsAuthorizationAndStart() async {
        let worker = FakeMirrorWorker()
        var authChecks = 0
        var ownershipReply: CheckedContinuation<Bool, Never>?
        let camera = CameraController(worker: worker, authorization: { authChecks += 1; return .authorized })
        camera.beforeCapture = { await withCheckedContinuation { ownershipReply = $0 } }
        camera.start()
        await settle { ownershipReply != nil }
        #expect(camera.hasCaptureLease && authChecks == 0)
        camera.setCaptureAllowed(false)
        worker.stops[0](true)
        #expect(camera.hasCaptureLease)
        ownershipReply?.resume(returning: true)
        await settle { !camera.hasCaptureLease }
        #expect(authChecks == 0 && worker.starts.isEmpty)
        camera.start()
        #expect(worker.starts.isEmpty) // blocked even through explicit start
        camera.setCaptureAllowed(true)
        #expect(worker.starts.isEmpty) // unblock is never a start
    }
    @Test func immediatelyCancelledHandoffNeverCallsHostPreflight() async {
        let worker = FakeMirrorWorker()
        var handoffs = 0
        let camera = CameraController(worker: worker, authorization: { .authorized })
        camera.beforeCapture = { handoffs += 1; return true }
        camera.start()
        camera.setCaptureAllowed(false)
        worker.stops[0](true)
        await settle { !camera.hasCaptureLease }
        #expect(handoffs == 0 && worker.starts.isEmpty)
    }

    @Test func workerFenceInvalidatesQueuedStartSynchronously() {
        let fence = CameraRequestFence()
        let start = fence.advance()
        #expect(fence.isCurrent(start))
        let stop = fence.advance()
        #expect(!fence.isCurrent(start) && fence.isCurrent(stop))
        let laterStart = fence.advance()
        #expect(!fence.isCurrent(start) && !fence.isCurrent(stop) && fence.isCurrent(laterStart))
    }

}
