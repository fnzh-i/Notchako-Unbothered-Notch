import AVFoundation
import os
import SwiftUI

/// Soft "pop" sounds for hovering and clicking.
///
/// How it stays instant: one audio stream stays open and mixes every pop
/// itself. A click just adds a "voice" to a list; the audio thread sums the
/// voices into the output on its next tick (~5 ms). Nothing is stopped,
/// restarted or re-queued per pop, so rapid clicks all land right away and
/// overlap naturally. "Bubble size" is applied right in the mixer by reading
/// the clip faster or slower (deeper / higher), so there's no extra effect in
/// the chain. The stream pauses after 20 s of silence.
@MainActor
enum Sounds {
    enum Kind { case hover, press }

    // Follow Settings → Sounds.
    static var enabled = true { didSet { mixer.setVolume(enabled ? volume : 0) } }
    static var hoverEnabled = true
    static var pressEnabled = true
    static var volume: Float = 0.35 { didSet { mixer.setVolume(enabled ? volume : 0) } }
    /// Lower = bigger, deeper bubble; higher = smaller, higher.
    static var pitch: Float = 1

    static var isLoaded: Bool { hoverClip != nil && pressClip != nil }
    /// How many pops were asked to play (for tests).
    private(set) static var requested = 0

    private static let hoverClip = Clip(section: "__pop_hover")
    private static let pressClip = Clip(section: "__pop_press")
    private static let mixer = PopMixer()

    private static let engine = AVAudioEngine()
    private static var source: AVAudioSourceNode?
    private static var idleWork: DispatchWorkItem?
    private static var deviceObserver: NSObjectProtocol?
    private static var lastHover = Date.distantPast

    /// Plays a pop. Every click pops, however fast you click. Hover pops
    /// only skip exact duplicates (two views reporting one hover).
    static func play(_ kind: Kind) {
        guard enabled, kind == .hover ? hoverEnabled : pressEnabled,
              let clip = kind == .hover ? hoverClip : pressClip else { return }
        if kind == .hover {
            let now = Date()
            if now.timeIntervalSince(lastHover) < 0.03 { return }
            lastHover = now
        }
        requested += 1
        mixer.add(clip, gain: kind == .hover ? 0.8 : 1, rate: min(max(pitch, 0.5), 2))
        _ = start()
        pauseWhenIdle()
    }

    /// Opens the stream before the first pop is needed (as the pointer
    /// reaches the notch), so that pop is instant too.
    static func warmUp() {
        guard enabled, hoverEnabled || pressEnabled, start() else { return }
        pauseWhenIdle()
    }

    // MARK: Stream

    private static func start() -> Bool {
        if source == nil {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            let mixer = self.mixer
            let node = AVAudioSourceNode(format: format) { _, _, frames, list -> OSStatus in
                mixer.render(into: UnsafeMutableAudioBufferListPointer(list), frames: Int(frames))
                return noErr
            }
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            source = node
            mixer.setVolume(enabled ? volume : 0)
            // Headphones / AirPods / speakers changed: macOS stops the engine.
            // The next pop simply starts it again on the new device.
            deviceObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { _ in
                MainActor.assumeIsolated { engine.stop() }
            }
        }
        if !engine.isRunning {
            setSmallBuffer()
            engine.prepare()
            do { try engine.start() } catch { return false }
        }
        return true
    }

    /// 256 frames ≈ 5 ms per audio tick (the default is about twice that).
    private static func setSmallBuffer() {
        guard let unit = engine.outputNode.audioUnit else { return }
        var frames: UInt32 = 256
        AudioUnitSetProperty(unit, kAudioDevicePropertyBufferFrameSize, kAudioUnitScope_Global, 0,
                             &frames, UInt32(MemoryLayout<UInt32>.size))
    }

    /// Lets the audio hardware rest when nothing has played for a while.
    private static func pauseWhenIdle() {
        idleWork?.cancel()
        let work = DispatchWorkItem { if engine.isRunning { engine.pause() } }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    // MARK: Clip data (also used by tests)

    /// Samples (−1…1) from a PCM16 mono WAV's "data" chunk.
    nonisolated static func pcm16Samples(_ wav: Data) -> [Float] {
        let b = [UInt8](wav)
        func u32(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 | Int(b[i + 2]) << 16 | Int(b[i + 3]) << 24 }
        var i = 12
        while i + 8 <= b.count {
            let id = String(bytes: b[i..<i + 4], encoding: .ascii)
            let len = u32(i + 4)
            if id == "data" {
                let end = min(i + 8 + len, b.count)
                var out: [Float] = []
                out.reserveCapacity((end - i - 8) / 2)
                var j = i + 8
                while j + 1 < end {
                    out.append(Float(Int16(bitPattern: UInt16(b[j]) | UInt16(b[j + 1]) << 8)) / 32768)
                    j += 2
                }
                return out
            }
            i += 8 + len + (len & 1)
        }
        return []
    }

    /// Tiny fade in (0.5 ms) and out (4 ms). The click clip is cut from a
    /// longer recording and would otherwise end mid-wave with a "tick".
    nonisolated static func applyFades(_ s: UnsafeMutablePointer<Float>, count: Int) {
        let fadeIn = min(24, count / 4), fadeOut = min(192, count / 3)
        for i in 0..<fadeIn { s[i] *= Float(i) / Float(fadeIn) }
        for i in 0..<fadeOut { s[count - 1 - i] *= Float(i) / Float(fadeOut) }
    }
}

/// A pop recording, decoded once into memory and never freed.
final class Clip: @unchecked Sendable {
    let samples: UnsafeMutablePointer<Float>
    /// Number of real samples (one extra silent sample follows for interpolation).
    let count: Int

    convenience init?(section: String) {
        var size: UInt = 0
        let header = UnsafeRawPointer(#dsohandle).assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(header, "__TEXT", section, &size), size > 44 else { return nil }
        self.init(samples: Sounds.pcm16Samples(Data(bytes: bytes, count: Int(size))))
    }

    init?(samples decoded: [Float]) {
        guard decoded.count > 8 else { return nil }
        count = decoded.count
        samples = .allocate(capacity: count + 1)
        for (i, s) in decoded.enumerated() { samples[i] = s }
        samples[count] = 0
        Sounds.applyFades(samples, count: count)
    }
}

/// Mixes up to 8 overlapping pops on the audio thread.
final class PopMixer: @unchecked Sendable {
    private struct Voice {
        let clip: Clip
        var position: Float = 0
        let gain: Float
        let rate: Float
        let queuedAt: UInt64
    }
    private struct State {
        var voices: [Voice] = []
        var volume: Float = 0.35
    }

    static let maxVoices = 8
    /// A pop that couldn't start within 75 ms (device switch, hiccup) is
    /// dropped, so late pops never fire after you've stopped clicking.
    private static let maxWaitNanos: UInt64 = 75_000_000

    private let state: OSAllocatedUnfairLock<State> = {
        var s = State()
        s.voices.reserveCapacity(maxVoices + 1)
        return OSAllocatedUnfairLock(initialState: s)
    }()

    func setVolume(_ v: Float) { state.withLock { $0.volume = min(max(v, 0), 1) } }

    func add(_ clip: Clip, gain: Float, rate: Float) {
        let voice = Voice(clip: clip, gain: gain, rate: rate, queuedAt: DispatchTime.now().uptimeNanoseconds)
        state.withLock { s in
            s.voices.append(voice)
            if s.voices.count > Self.maxVoices { s.voices.removeFirst(s.voices.count - Self.maxVoices) }
        }
    }

    /// Voices currently waiting or playing (for tests).
    var activeVoices: Int { state.withLock { $0.voices.count } }

    /// Audio thread: sums every voice into the output. Never waits on a lock:
    /// if the main thread is mid-update, this tick is simply silent.
    func render(into buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard let left = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        left.update(repeating: 0, count: frames)
        right?.update(repeating: 0, count: frames)

        nonisolated(unsafe) let out = left   // only touched on this audio thread
        _ = state.withLockIfAvailable { s in
            guard !s.voices.isEmpty else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            s.voices.removeAll { $0.position == 0 && now &- $0.queuedAt > Self.maxWaitNanos }
            let volume = s.volume
            for v in s.voices.indices {
                let clip = s.voices[v].clip
                let gain = s.voices[v].gain * volume, rate = s.voices[v].rate
                var pos = s.voices[v].position
                let last = Float(clip.count - 1)
                for i in 0..<frames {
                    if pos >= last { break }
                    let idx = Int(pos), frac = pos - Float(idx)
                    // Linear interpolation so any bubble size sounds smooth.
                    let sample = clip.samples[idx] + (clip.samples[idx + 1] - clip.samples[idx]) * frac
                    out[i] += sample * gain
                    pos += rate
                }
                s.voices[v].position = pos
            }
            s.voices.removeAll { $0.position >= Float($0.clip.count - 1) }
        }
        for i in 0..<frames { left[i] = min(max(left[i], -1), 1) }
        right?.update(from: left, count: frames)
    }
}

extension View {
    /// Pop when the pointer moves onto this view.
    func hoverPop() -> some View {
        onHover { inside in if inside { Sounds.play(.hover) } }
    }
}
