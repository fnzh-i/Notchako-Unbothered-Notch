import Accelerate
import AudioToolbox
import CoreAudio
import os
import SwiftUI

/// Listens to the Mac's audio output (a Core Audio "process tap") and turns it
/// into 4 bouncing levels: bass, low-mids, mids, highs.
///
/// Audio is analysed in memory and thrown away immediately: nothing is
/// recorded or saved. It only runs while bars are on screen and music plays.
final class AudioLevelTap: @unchecked Sendable {
    static let bandCount = 4
    /// Band edges in Hz.
    static let bandEdges: [Float] = [40, 160, 600, 2500, 9000]

    private struct Shared {
        var levels = [Float](repeating: 0, count: AudioLevelTap.bandCount)
        var lastSignal = Date.distantPast
    }
    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private let queue = DispatchQueue(label: "notchako.audiotap", qos: .userInteractive)

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var running = false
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
        shared.withLock { ($0.levels, Date().timeIntervalSince($0.lastSignal) < 1.0) }
    }

    func setActive(_ active: Bool) {
        queue.async { [self] in
            if active && !running { start() } else if !active && running { stop() }
        }
    }

    // MARK: Core Audio

    private func start() {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return }
        tapID = tap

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
        var device = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device) == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            return
        }
        aggregateID = device

        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.process(input)
        }
        guard status == noErr, AudioDeviceStart(aggregateID, procID) == noErr else {
            stop()
            return
        }
        running = true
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
        running = false
        ringCount = 0
        shared.withLock { $0.levels = [Float](repeating: 0, count: Self.bandCount) }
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

    private func process(_ list: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let buffer = buffers.first, let data = buffer.mData else { return }
        let channels = max(Int(buffer.mNumberChannels), 1)
        let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let samples = data.assumingMemoryBound(to: Float.self)
        for frame in 0..<frames {
            ring[ringCount] = samples[frame * channels]
            ringCount += 1
            if ringCount == n {
                analyse()
                // Keep the second half (50% overlap).
                ring.withUnsafeMutableBufferPointer { r in
                    for i in 0..<(n - hop) { r[i] = r[i + hop] }
                }
                ringCount = n - hop
            }
        }
    }

    private func analyse() {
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
        shared.withLock {
            $0.levels = levels
            if loud { $0.lastSignal = Date() }
        }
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

/// Gentle, musical-looking motion for when live audio isn't available.
enum SyntheticLevels {
    static func levels(at date: Date) -> [Float] {
        let t = date.timeIntervalSinceReferenceDate
        let speeds = [5.1, 7.3, 6.2, 8.9]
        let phases = [0.0, 1.7, 3.1, 4.4]
        return (0..<AudioLevelTap.bandCount).map { i in
            let wave = abs(sin(t * speeds[i] + phases[i])) * (0.65 + 0.35 * sin(t * 1.3 + Double(i)))
            return Float(0.25 + 0.7 * wave)
        }
    }
}

/// The bouncing bars. Drawn with 4 Core Animation layers on a display link,
/// so each frame only moves 4 layers instead of re-laying out the notch.
struct AudioBars: View {
    let model: NotchModel
    let color: Color
    var barWidth: CGFloat = 3.5
    var height: CGFloat = 20

    var body: some View {
        let playing = model.nowPlaying.info?.playing ?? false
        if model.isSnapshot {
            // Image renders can't draw the layer-backed bars, so draw a still frame.
            HStack(alignment: .center, spacing: barWidth * 0.75) {
                ForEach([0.55, 0.9, 0.4, 0.75], id: \.self) { level in
                    Capsule().fill(color).frame(width: barWidth, height: max(barWidth, height * level))
                }
            }
            .frame(width: barWidth * 4 + barWidth * 0.75 * 3, height: height)
            .accessibilityHidden(true)
        } else {
            bars(playing)
        }
    }

    private func bars(_ playing: Bool) -> some View {
        BarsLayerView(playing: playing, color: NSColor(color), barWidth: barWidth) { [weak model] in
            model?.visualizerLevels(at: Date()) ?? [0, 0, 0, 0]
        }
        .frame(width: barWidth * 4 + barWidth * 0.75 * 3, height: height)
        .onAppear { model.visualizerAppeared() }
        .onDisappear { model.visualizerDisappeared() }
        .accessibilityHidden(true)
    }
}

private struct BarsLayerView: NSViewRepresentable {
    let playing: Bool
    let color: NSColor
    let barWidth: CGFloat
    let levels: @MainActor () -> [Float]

    func makeNSView(context: Context) -> BarsNSView { BarsNSView() }

    func updateNSView(_ view: BarsNSView, context: Context) {
        view.barWidth = barWidth
        view.levels = levels
        view.setColor(color)
        view.playing = playing
    }
}

final class BarsNSView: NSView {
    var barWidth: CGFloat = 3.5
    var levels: (@MainActor () -> [Float])?
    var playing = false { didSet { if playing != oldValue { updateLink() } } }

    private let bars = (0..<4).map { _ in CALayer() }
    private var link: CADisplayLink?
    private var shown: [CGFloat] = [0, 0, 0, 0]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for bar in bars { layer?.addSublayer(bar) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func setColor(_ color: NSColor) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for bar in bars { bar.backgroundColor = color.cgColor }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLink()
    }

    override func layout() {
        super.layout()
        draw(levels: shown)
    }

    /// The display link only runs while music plays and the bars are on screen.
    private func updateLink() {
        let run = playing && window != nil
        if run, link == nil {
            let l = displayLink(target: self, selector: #selector(tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            l.add(to: .main, forMode: .common)
            link = l
        } else if !run, let l = link {
            l.invalidate()
            link = nil
            shown = [0, 0, 0, 0]
            draw(levels: shown)
        }
    }

    @objc private func tick() {
        let l = levels?() ?? []
        // Middle bars first so the shape peaks in the centre.
        let order = [1, 0, 2, 3]
        shown = order.map { $0 < l.count ? CGFloat(l[$0]) : 0 }
        draw(levels: shown)
    }

    private func draw(levels: [CGFloat]) {
        let h = bounds.height
        let gap = barWidth * 0.75
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, bar) in bars.enumerated() {
            let barH = max(barWidth, h * (0.18 + 0.82 * levels[i]))
            bar.frame = CGRect(x: CGFloat(i) * (barWidth + gap), y: (h - barH) / 2, width: barWidth, height: barH)
            bar.cornerRadius = barWidth / 2
        }
        CATransaction.commit()
    }
}
