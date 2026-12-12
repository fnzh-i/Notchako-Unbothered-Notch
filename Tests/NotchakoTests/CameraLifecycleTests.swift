import AVFoundation
import Foundation
import Testing
@testable import Notchako

private final class FakeMirrorWorker: MirrorCaptureWorker {
    let session = AVCaptureSession()
    var starts = 0
    var stops = 0
    var completion: (@Sendable (Bool) -> Void)?
    func start(_ done: @escaping @Sendable (Bool) -> Void) {
        starts += 1
        completion = done
    }
    func stop(_ done: @escaping @Sendable () -> Void) { stops += 1; done() }
}

private final class PermissionReply: @unchecked Sendable {
    var callback: (@Sendable (Bool) -> Void)?
}

@MainActor
@Suite struct CameraLifecycleTests {
    @Test func latePermissionDoesNotRestartClosedMirror() async {
        let worker = FakeMirrorWorker()
        let reply = PermissionReply()
        let camera = CameraController(worker: worker, authorization: { .notDetermined },
                                      requestAccess: { reply.callback = $0 })
        camera.start()
        // Direct must first await camera ownership handoff.
        for _ in 0..<10 { await Task.yield() }
        #expect(reply.callback != nil)
        camera.stop()
        reply.callback?(true)
        for _ in 0..<10 { await Task.yield() }
        #expect(camera.status == .idle)
        #expect(worker.starts == 0)
    }

    @Test func oldStartCallbackCannotCompleteNewRequest() async {
        let worker = FakeMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .authorized })
        camera.start()
        for _ in 0..<10 { await Task.yield() }
        let first = worker.completion
        camera.stop()
        camera.start()
        for _ in 0..<10 { await Task.yield() }
        first?(true)
        for _ in 0..<10 { await Task.yield() }
        #expect(camera.status == .starting)
        worker.completion?(true)
        for _ in 0..<10 { await Task.yield() }
        #expect(camera.status == .running)
        #expect(worker.starts == 2)
        camera.stop()
    }

    @Test func deniedCameraNeverStartsWorker() async {
        let worker = FakeMirrorWorker()
        let camera = CameraController(worker: worker, authorization: { .denied })
        camera.start()
        for _ in 0..<10 { await Task.yield() }
        #expect(camera.status == .denied)
        #expect(worker.starts == 0)
    }
}
