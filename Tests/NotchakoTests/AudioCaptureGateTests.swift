#if !EXTENSION_HOST
import Foundation
import Testing
@testable import Notchako

@Suite struct AudioCaptureGateTests {
    @Test func staleHardwareGenerationsNeverPublishAfterRevocation() {
        let gate = AudioCaptureGate()
        let now = Date(timeIntervalSince1970: 1000)
        let first = gate.request(true)
        gate.publish([1, 1, 1, 1], loud: true, generation: first, now: now)
        #expect(gate.snapshot(now: now).live)
        let off = gate.request(false)
        #expect(!gate.isCurrent(first) && !gate.isCurrent(off))
        #expect(!gate.snapshot(now: now).live)
        #expect(gate.snapshot(now: now).levels == [0, 0, 0, 0])
        gate.publish([1, 1, 1, 1], loud: true, generation: first, now: now)
        #expect(gate.snapshot(now: now).levels == [0, 0, 0, 0])
        let fresh = gate.request(true)
        #expect(fresh != first && gate.isCurrent(fresh))
        gate.publish([1, 1, 1, 1], loud: true, generation: first, now: now)
        #expect(!gate.snapshot(now: now).live)
        gate.publish([0.25, 0.5, 0.75, 1], loud: true, generation: fresh, now: now)
        #expect(gate.snapshot(now: now).levels == [0.25, 0.5, 0.75, 1])
        #expect(gate.snapshot(now: now).live)
        #expect(!gate.snapshot(now: now.addingTimeInterval(1.1)).live)
    }
}
#endif
