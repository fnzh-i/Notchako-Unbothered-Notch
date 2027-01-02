import AVFoundation
import Testing
@testable import Notchako

@MainActor @Suite(.serialized) struct SoundTests {
    @Test func popSoundsAreBuiltIntoTheApp() {
        #expect(Sounds.isLoaded)
    }

    @Test func soundsAreOnByDefaultAndCanBeTurnedOff() {
        let prefs = Preferences(store: UserDefaults(suiteName: "sounds-\(UUID())")!)
        #expect(prefs.soundsEnabled)
        // Real application launch explicitly applies the current preference;
        // do not inherit the global player state from another fixture.
        prefs.applySounds()
        #expect(Sounds.enabled)
        prefs.soundsEnabled = false
        #expect(!Sounds.enabled)
        prefs.resetToDefaults()
        #expect(Sounds.enabled)
    }

    @Test func volumeAndBubbleSizeReachThePlayerAndReset() {
        let prefs = Preferences(store: UserDefaults(suiteName: "sounds-\(UUID())")!)
        prefs.soundVolume = 0.8
        prefs.soundPitch = 0.6
        prefs.hoverSounds = false
        #expect(Sounds.volume == 0.8)
        #expect(Sounds.pitch == 0.6)
        #expect(!Sounds.hoverEnabled && Sounds.pressEnabled)
        prefs.resetToDefaults()
        #expect(Sounds.volume == 0.35 && Sounds.pitch == 1 && Sounds.hoverEnabled)
    }

    @Test func soundsTabFitsInsideTheNotch() {
        // The window is 460 pt tall; the notch strip is about 32 pt.
        for tab in SettingsTab.allCases { #expect(tab.bodyHeight + 38 <= 460) }
    }

    @Test func clipsStartAndEndSilentlySoTheyNeverCrack() {
        var samples: [Float] = Array(repeating: 0.5, count: 3616)
        samples.withUnsafeMutableBufferPointer { Sounds.applyFades($0.baseAddress!, count: $0.count) }
        #expect(samples.first == 0)
        #expect(abs(samples.last!) < 0.01)
        // Smooth edges: no big jump between neighbouring samples.
        let jumps = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        #expect(jumps.max()! < 0.03)
    }

    @Test func readsTheBuiltInWavCorrectly() {
        // 44-byte header + two samples: 16384 (0.5) and -32768 (-1.0)
        var wav = Data("RIFF".utf8) + Data([0, 0, 0, 0]) + Data("WAVE".utf8)
        wav += Data("fmt ".utf8) + Data([16, 0, 0, 0]) + Data(repeating: 0, count: 16)
        wav += Data("data".utf8) + Data([4, 0, 0, 0]) + Data([0x00, 0x40, 0x00, 0x80])
        #expect(Sounds.pcm16Samples(wav) == [0.5, -1.0])
    }

    @Test func everyClickPopsEvenWhenClickingFast() {
        let prefs = Preferences(store: UserDefaults(suiteName: "sounds-\(UUID())")!)
        prefs.resetToDefaults()
        let before = Sounds.requested
        for _ in 0..<10 { Sounds.play(.press) }
        #expect(Sounds.requested - before == 10)
    }

    // MARK: Mixer

    private func render(_ mixer: PopMixer, frames: Int) -> [Float] {
        var left = [Float](repeating: 0, count: frames), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                let list = AudioBufferList.allocate(maximumBuffers: 2)
                list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: l.baseAddress)
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: r.baseAddress)
                mixer.render(into: list, frames: frames)
                free(list.unsafeMutablePointer)
            }
        }
        #expect(left == right)            // centred: same in both speakers
        return left
    }

    @Test func aPopIsHeardOnTheVeryNextAudioTick() throws {
        let clip = try #require(Clip(samples: (0..<480).map { _ in 0.5 }))
        let mixer = PopMixer()
        mixer.setVolume(1)
        mixer.add(clip, gain: 1, rate: 1)
        let out = render(mixer, frames: 256)
        #expect(out.max()! > 0.4)
    }

    @Test func rapidClicksOverlapUpToEightVoices() throws {
        let clip = try #require(Clip(samples: (0..<4800).map { _ in 0.05 }))
        let mixer = PopMixer()
        for _ in 0..<12 { mixer.add(clip, gain: 1, rate: 1) }
        #expect(mixer.activeVoices == PopMixer.maxVoices)
        let out = render(mixer, frames: 256)
        #expect(out[200] > 0.05 * 0.35 * 7)   // all voices sound together
        #expect(out.allSatisfy { abs($0) <= 1 })
    }

    @Test func biggerBubblePlaysLonger() throws {
        let clip = try #require(Clip(samples: (0..<512).map { _ in 0.5 }))
        func length(_ rate: Float) -> Int {
            let mixer = PopMixer()
            mixer.add(clip, gain: 1, rate: rate)
            var total = 0
            for _ in 0..<8 { total += render(mixer, frames: 256).filter { $0 != 0 }.count }
            return total
        }
        #expect(length(0.5) > length(1) && length(1) > length(2))
    }
}
