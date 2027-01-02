import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import os

/// Listens to the Mac's audio output (a Core Audio "process tap") and turns it
/// into 4 bouncing levels: bass, low-mids, mids, highs.
///
/// Audio is analysed in memory and thrown away immediately: nothing is
/// recorded or saved. It only runs while bars are on screen and music plays.
final class AudioLevelTap: AudioLevelSource, @unchecked Sendable {
    static let bandCount = AudioBands.count
    /// Band edges in Hz.
    static let bandEdges: [Float] = [40, 160, 600, 2500, 9000]

    private let gate = AudioCaptureGate()
    private let queue = DispatchQueue(label: "notchako.audiotap", qos: .userInteractive)

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var runningGeneration: UInt64?
    private var sampleRate: Float = 48_000

    // FFT working memory (allocated once).
    private let n = 1024
    private let hop = 512
    private lazy var setup = vDSP_create_fftsetup(vDSP_Length(10), FFTRadix(kFFTRadix2))!
    private lazy var window: [Float] = {
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        return w
    }()
    private var ring = [Float](repeating: 0, count: 1024)
    private var ringCount = 0
    private var windowed = [Float](repeating: 0, count: 1024)
    private var real = [Float](repeating: 0, count: 512)
    private var imag = [Float](repeating: 0, count: 512)
    private var magnitudes = [Float](repeating: 0, count: 512)
    private var peaks = [Float](repeating: 1e-4, count: AudioLevelTap.bandCount)
    private var smoothed = [Float](repeating: 0, count: AudioLevelTap.bandCount)

    /// Latest levels (0…1) and whether real audio arrived recently.
    func snapshot() -> (levels: [Float], live: Bool) {
        gate.snapshot()
    }

    func setActive(_ active: Bool) {
        // Revoke and zero synchronously, before the hardware queue processes
        // the request. A previously queued start or callback cannot rearm.
        let generation = gate.request(active)
        queue.async { [self] in
            if let runningGeneration, runningGeneration != generation { stop() }
            guard gate.isCurrent(generation), runningGeneration == nil else { return }
            start(generation: generation)
        }
    }

    // MARK: Core Audio

    private func start(generation: UInt64) {
        guard gate.isCurrent(generation) else { return }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return }
        tapID = tap
        guard gate.isCurrent(generation) else { stop(); return }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format) == noErr, format.mSampleRate > 0 {
            sampleRate = Float(format.mSampleRate)
        }

        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Notchako Visualizer",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        if let output = Self.defaultOutputUID() {
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = output
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: output]]
        }
        guard gate.isCurrent(generation) else { stop(); return }
        var device = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device) == noErr else {
            stop()
            return
        }
        aggregateID = device
        guard gate.isCurrent(generation) else { stop(); return }

        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.process(input, generation: generation)
        }
        guard status == noErr, gate.isCurrent(generation),
              AudioDeviceStart(aggregateID, procID) == noErr else {
            stop()
            return
        }
        guard gate.isCurrent(generation) else { stop(); return }
        runningGeneration = generation
    }

    private func stop() {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        runningGeneration = nil
        ringCount = 0
        ring = [Float](repeating: 0, count: n)
        windowed = [Float](repeating: 0, count: n)
        real = [Float](repeating: 0, count: n / 2)
        imag = [Float](repeating: 0, count: n / 2)
        magnitudes = [Float](repeating: 0, count: n / 2)
        peaks = [Float](repeating: 1e-4, count: Self.bandCount)
        smoothed = [Float](repeating: 0, count: Self.bandCount)
    }

    private static func defaultOutputUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    // MARK: Analysis

    private func process(_ list: UnsafePointer<AudioBufferList>, generation: UInt64) {
        guard gate.isCurrent(generation) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let buffer = buffers.first, let data = buffer.mData else { return }
        let channels = max(Int(buffer.mNumberChannels), 1)
        let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let samples = data.assumingMemoryBound(to: Float.self)
        for frame in 0..<frames {
            ring[ringCount] = samples[frame * channels]
            ringCount += 1
            if ringCount == n {
                analyse(generation: generation)
                // Keep the second half (50% overlap).
                ring.withUnsafeMutableBufferPointer { r in
                    for i in 0..<(n - hop) { r[i] = r[i + hop] }
                }
                ringCount = n - hop
            }
        }
    }

    private func analyse(generation: UInt64) {
        guard gate.isCurrent(generation) else { return }
        vDSP_vmul(ring, 1, window, 1, &windowed, 1, vDSP_Length(n))
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, vDSP_Length(10), FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
            }
        }

        let levels = Self.bandLevels(magnitudes: magnitudes, sampleRate: sampleRate, fftSize: n,
                                     peaks: &peaks, smoothed: &smoothed)
        let loud = magnitudes.reduce(0, +) > 1e-6
        gate.publish(levels, loud: loud, generation: generation)
    }

    /// Turns FFT magnitudes into 0…1 band levels. Each band is compared to its
    /// own recent peak, so the bars react to beats at any volume. Pure function
    /// (unit tested).
    static func bandLevels(magnitudes: [Float], sampleRate: Float, fftSize: Int,
                           peaks: inout [Float], smoothed: inout [Float]) -> [Float] {
        let binHz = sampleRate / Float(fftSize)
        var out = [Float](repeating: 0, count: bandCount)
        for band in 0..<bandCount {
            let lo = max(1, Int(bandEdges[band] / binHz))
            let hi = min(magnitudes.count - 1, max(lo, Int(bandEdges[band + 1] / binHz)))
            var sum: Float = 0
            for i in lo...hi { sum += magnitudes[i] }
            let energy = sqrt(sum / Float(hi - lo + 1))
            peaks[band] = max(energy, peaks[band] * 0.995, 1e-4)
            var level = energy / peaks[band]
            level = pow(level, 1.6)                       // make beats pop
            // Fast attack, slower release: snappy but not jittery.
            let k: Float = level > smoothed[band] ? 0.65 : 0.18
            smoothed[band] += (level - smoothed[band]) * k
            out[band] = min(max(smoothed[band], 0), 1)
        }
        return out
    }
}

/// Pure, hardware-independent privacy gate: a stop is observable immediately
/// and invalidates all previous asynchronous starts and frame publications.
final class AudioCaptureGate: @unchecked Sendable {
    private struct State {
        var wanted = false
        var generation: UInt64 = 0
        var levels = [Float](repeating: 0, count: AudioBands.count)
        var lastSignal = Date.distantPast
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    @discardableResult
    func request(_ wanted: Bool) -> UInt64 {
        state.withLock {
            if $0.wanted != wanted {
                $0.generation &+= 1
                $0.wanted = wanted
            }
            if !wanted {
                $0.levels = [Float](repeating: 0, count: AudioBands.count)
                $0.lastSignal = .distantPast
            }
            return $0.generation
        }
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        state.withLock { $0.wanted && $0.generation == generation }
    }

    func publish(_ levels: [Float], loud: Bool, generation: UInt64, now: Date = .now) {
        state.withLock {
            guard $0.wanted, $0.generation == generation else { return }
            $0.levels = levels
            if loud { $0.lastSignal = now }
        }
    }

    func snapshot(now: Date = .now) -> (levels: [Float], live: Bool) {
        state.withLock { ($0.levels, $0.wanted && now.timeIntervalSince($0.lastSignal) < 1.0) }
    }
}
