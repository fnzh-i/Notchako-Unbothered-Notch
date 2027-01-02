#if !EXTENSION_HOST
import CoreAudio
import Foundation
import Testing
@testable import Notchako

/// Pure fake HAL operations. The test never allocates a device, tap or IOProc.
@Suite struct AudioTapTeardownTests {
    private final class FakeHAL {
        var stopResult: OSStatus = noErr
        var procResult: OSStatus = noErr
        var aggregateResult: OSStatus = noErr
        var tapResult: OSStatus = noErr
        var absent = true
        var calls: [String] = []
        func release(_ resources: inout AudioTapResources<Int>) -> Bool {
            resources.release(stopIO: { id, proc in self.calls.append("stop:\(id):\(proc)"); return self.stopResult },
                              destroyIO: { id, proc in self.calls.append("proc:\(id):\(proc)"); return self.procResult },
                              destroyAggregate: { id in self.calls.append("aggregate:\(id)"); return self.aggregateResult },
                              aggregateAbsent: { id in self.calls.append("absent:\(id)"); return self.absent },
                              destroyTap: { id in self.calls.append("tap:\(id)"); return self.tapResult })
        }
    }

    private func allocated() -> AudioTapResources<Int> {
        var resources = AudioTapResources<Int>()
        resources.tapID = 11
        resources.aggregateID = 22
        resources.procID = 33
        resources.needsStopIO = true
        return resources
    }

    @Test func stopFailureRetainsEntireDependencyChain() {
        var resources = allocated()
        let hal = FakeHAL()
        hal.stopResult = kAudioHardwareUnspecifiedError
        #expect(!hal.release(&resources))
        #expect(!resources.isEmpty && resources.procID == 33 && resources.aggregateID == 22 && resources.tapID == 11)
        #expect(resources.needsStopIO && hal.calls == ["stop:22:33"])
        hal.stopResult = noErr
        #expect(hal.release(&resources) && resources.isEmpty)
        #expect(hal.calls == ["stop:22:33", "stop:22:33", "proc:22:33", "aggregate:22", "absent:22", "tap:11"])
    }

    @Test func procFailureDoesNotRepeatSuccessfulStopOrDestroyDependencies() {
        var resources = allocated()
        let hal = FakeHAL()
        hal.stopResult = kAudioHardwareNotRunningError
        hal.procResult = kAudioHardwareIllegalOperationError
        #expect(!hal.release(&resources))
        #expect(!resources.isEmpty && !resources.needsStopIO && resources.procID == 33)
        #expect(hal.calls == ["stop:22:33", "proc:22:33"])
        hal.procResult = noErr
        #expect(hal.release(&resources) && resources.isEmpty)
        #expect(hal.calls == ["stop:22:33", "proc:22:33", "proc:22:33", "aggregate:22", "absent:22", "tap:11"])
    }

    @Test func aggregateDestroyFailureAndAsynchronousRemovalRetainTap() {
        var resources = allocated()
        let hal = FakeHAL()
        hal.aggregateResult = kAudioHardwareUnspecifiedError
        #expect(!hal.release(&resources) && !resources.isEmpty)
        #expect(resources.procID == nil && resources.aggregateID == 22 && resources.tapID == 11)
        #expect(!resources.aggregateDestroyRequested)
        hal.aggregateResult = noErr
        hal.absent = false
        #expect(!hal.release(&resources) && resources.aggregateDestroyRequested)
        #expect(!resources.isEmpty && resources.tapID == 11)
        #expect(!hal.release(&resources)) // poll only; do not destroy an accepted object again
        #expect(hal.calls == ["stop:22:33", "proc:22:33", "aggregate:22", "aggregate:22", "absent:22", "absent:22"])
        hal.absent = true
        #expect(hal.release(&resources) && resources.isEmpty)
        #expect(hal.calls.suffix(2) == ["absent:22", "tap:11"])
    }

    @Test func tapFailureRetainsOnlyTapAndNoFurtherAllocationIsSafe() {
        var resources = allocated()
        let hal = FakeHAL()
        hal.tapResult = kAudioHardwareUnspecifiedError
        #expect(!hal.release(&resources) && !resources.isEmpty)
        #expect(resources.procID == nil && resources.aggregateID == kAudioObjectUnknown && resources.tapID == 11)
        var retry = AudioTeardownRetryBudget()
        var attempts = 1
        while retry.nextDelay() != nil { attempts += 1; #expect(!hal.release(&resources)) }
        #expect(attempts == 4 && !resources.isEmpty)
        #expect(retry.nextDelay() == nil && retry.nextDelay() == nil)
        #expect(hal.calls.filter { $0 == "tap:11" }.count == 4)
        #expect(hal.calls.filter { $0 == "aggregate:22" }.count == 1)
    }

    @Test func partialAllocationDoesNotStopUnstartedIOAndEmptyIsIdempotent() {
        var resources = AudioTapResources<Int>()
        let hal = FakeHAL()
        #expect(hal.release(&resources) && hal.calls.isEmpty)
        resources.tapID = 11
        resources.aggregateID = 22
        resources.procID = 33 // creation succeeded but start was never attempted
        #expect(hal.release(&resources) && resources.isEmpty)
        #expect(hal.calls == ["proc:22:33", "aggregate:22", "absent:22", "tap:11"])
        hal.calls.removeAll()
        resources.tapID = 11
        #expect(hal.release(&resources) && hal.calls == ["tap:11"])
    }

    @Test func failedGenerationRevocationClearsFramesButNeverNewerDemand() {
        let gate = AudioCaptureGate()
        let now = Date(timeIntervalSince1970: 1000)
        let first = gate.request(true)
        gate.publish([1, 1, 1, 1], loud: true, generation: first, now: now)
        gate.revoke(first)
        #expect(!gate.isCurrent(first) && !gate.snapshot(now: now).live)
        #expect(gate.snapshot(now: now).levels == [0, 0, 0, 0])
        let fresh = gate.request(true)
        gate.revoke(first)
        #expect(gate.isCurrent(fresh))
        gate.publish([1, 1, 1, 1], loud: true, generation: first, now: now)
        #expect(!gate.snapshot(now: now).live)
        gate.publish([0.2, 0.3, 0.4, 0.5], loud: true, generation: fresh, now: now)
        #expect(gate.snapshot(now: now).levels == [0.2, 0.3, 0.4, 0.5])
    }

    @Test func staleOffMainEnqueueCannotStopNewerCaptureOrErasePendingIntent() {
        let gate = AudioCaptureGate()
        let oldActive = gate.request(true)
        let oldRequested = DispatchSemaphore(value: 0)
        let newerQueued = DispatchSemaphore(value: 0)
        let oldQueued = DispatchSemaphore(value: 0)
        let fakeQueue = DispatchQueue(label: "audio.test.fake.serial.queue")
        // Access only on fakeQueue. Mirrors the production queue's use of the
        // authoritative command, not a real audio worker or CoreAudio device.
        final class FakeQueueState: @unchecked Sendable {
            var running: UInt64?
            var pending: UInt64?
            var stopped: [UInt64] = []
            init(running: UInt64) { self.running = running }
            func apply(_ generation: UInt64, gate: AudioCaptureGate) {
                guard let command = gate.queueCommand(for: generation, runningGeneration: running) else { return }
                pending = command.pendingStartGeneration
                if command.stopPrior, let running { stopped.append(running); self.running = nil }
                if let pending, running == nil { running = pending }
            }
        }
        let state = FakeQueueState(running: oldActive)
        DispatchQueue.global().async {
            let staleOff = gate.request(false)
            oldRequested.signal()
            // Force the old caller to enqueue after a newer caller.
            _ = newerQueued.wait(timeout: .now() + 5)
            fakeQueue.async { state.apply(staleOff, gate: gate); oldQueued.signal() }
        }
        #expect(oldRequested.wait(timeout: .now() + 5) == .success)
        let newer = gate.request(true)
        fakeQueue.async { state.apply(newer, gate: gate) }
        newerQueued.signal()
        #expect(oldQueued.wait(timeout: .now() + 5) == .success)
        fakeQueue.sync {
            #expect(state.running == newer && state.pending == newer && state.stopped == [oldActive])
        }
        let currentOff = gate.request(false)
        fakeQueue.sync {
            state.apply(currentOff, gate: gate)
            #expect(state.running == nil && state.pending == nil && state.stopped == [oldActive, newer])
            // A stale old active command cannot overwrite the valid stop.
            state.apply(newer, gate: gate)
            #expect(state.running == nil && state.pending == nil)
        }
    }

}
#endif
