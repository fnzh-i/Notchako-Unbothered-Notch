import Foundation
import Observation
import SwiftUI

/// Tiny tile on the home page, or the full-size mirror page.
enum MirrorStyle: String, CaseIterable, Identifiable {
    case tiny, full
    var id: Self { self }
    var title: String { self == .tiny ? "Tiny" : "Full" }
}

/// Shapes for the tiny mirror tile.
enum MirrorShape: String, CaseIterable, Identifiable {
    case circle, squircle, rounded, square
    var id: Self { self }
    var title: String { rawValue.capitalized }

    func cornerRadius(_ size: CGFloat) -> CGFloat {
        switch self {
        case .circle: size / 2
        case .squircle: size * 0.32
        case .rounded: size * 0.18
        case .square: size * 0.05
        }
    }
    /// Squircle uses Apple's smooth "continuous" corners.
    var style: RoundedCornerStyle { self == .squircle ? .continuous : .circular }
}

/// How the music bars move.
enum VisualizerMode: String, CaseIterable, Identifiable {
    case live, animated
    var id: Self { self }
    var title: String { self == .live ? "Live audio" : "Animated" }
}

/// Everything the user can change in Settings. Saved automatically to
/// UserDefaults, and the notch reacts live because this class is @Observable.
@Observable
@MainActor
final class Preferences {
    enum Defaults {
        // General
        static let hapticsEnabled = true
        static let soundsEnabled = true
        static let hoverSounds = true
        static let clickSounds = true
        static let soundVolume = 0.35
        static let soundPitch = 1.0
        static let openDelay = 0.0
        static let closeDelay = 0.15
        static let showCameraButton = true
        static let mirrorFlip = true
        static let mirrorStyle = MirrorStyle.tiny
        static let mirrorShape = MirrorShape.circle
        // Notch
        static let expandedWidth = 520.0
        static let expandedHeight = 128.0
        static let cornerRadius = 44.0
        static let bounce = 0.26
        static let animationResponse = 0.40
        static let showShadow = true
        // Notifications
        static let chargingAlert = true
        static let lowBatteryAlert = true
        static let lowBatteryThreshold = 20
        static let fullChargeAlert = true
        static let peekDuration = 2.0
        // Music
        static let showNowPlaying = true
        static let showMusicActivity = true
        static let visualizerMode = VisualizerMode.live
        static let tintFromArtwork = true
        static let showSourceIcon = true
    }

    /// Height of the camera mirror page (below the hardware notch).
    static let mirrorHeight = 190.0

    @ObservationIgnored private let store: UserDefaults

    // MARK: General
    var hapticsEnabled: Bool { didSet { store.set(hapticsEnabled, forKey: "hapticsEnabled") } }
    /// Soft pops when hovering and clicking.
    var soundsEnabled: Bool { didSet { store.set(soundsEnabled, forKey: "soundsEnabled"); applySounds() } }
    var hoverSounds: Bool { didSet { store.set(hoverSounds, forKey: "hoverSounds"); applySounds() } }
    var clickSounds: Bool { didSet { store.set(clickSounds, forKey: "clickSounds"); applySounds() } }
    /// 0…1
    var soundVolume: Double { didSet { store.set(soundVolume, forKey: "soundVolume"); applySounds() } }
    /// 0.5 = big, deep bubble · 1 = original · 2 = tiny, high bubble
    var soundPitch: Double { didSet { store.set(soundPitch, forKey: "soundPitch"); applySounds() } }

    /// Hands the sound settings to the player.
    func applySounds() {
        Sounds.enabled = soundsEnabled
        Sounds.hoverEnabled = hoverSounds
        Sounds.pressEnabled = clickSounds
        Sounds.volume = Float(soundVolume)
        Sounds.pitch = Float(soundPitch)
    }
    var openDelay: Double { didSet { store.set(openDelay, forKey: "openDelay") } }
    var closeDelay: Double { didSet { store.set(closeDelay, forKey: "closeDelay") } }
    var showCameraButton: Bool { didSet { store.set(showCameraButton, forKey: "showCameraButton") } }
    var mirrorFlip: Bool { didSet { store.set(mirrorFlip, forKey: "mirrorFlip") } }
    var mirrorStyle: MirrorStyle { didSet { store.set(mirrorStyle.rawValue, forKey: "mirrorStyle") } }
    var mirrorShape: MirrorShape { didSet { store.set(mirrorShape.rawValue, forKey: "mirrorShape") } }

    // MARK: Notch
    var expandedWidth: Double { didSet { store.set(expandedWidth, forKey: "expandedWidth") } }
    var expandedHeight: Double { didSet { store.set(expandedHeight, forKey: "expandedHeight") } }
    var cornerRadius: Double { didSet { store.set(cornerRadius, forKey: "cornerRadius") } }
    var bounce: Double { didSet { store.set(bounce, forKey: "bounce") } }
    var animationResponse: Double { didSet { store.set(animationResponse, forKey: "animationResponse") } }
    var showShadow: Bool { didSet { store.set(showShadow, forKey: "showShadow") } }

    // MARK: Notifications
    var chargingAlert: Bool { didSet { store.set(chargingAlert, forKey: "chargingAlert") } }
    var lowBatteryAlert: Bool { didSet { store.set(lowBatteryAlert, forKey: "lowBatteryAlert") } }
    var lowBatteryThreshold: Int { didSet { store.set(lowBatteryThreshold, forKey: "lowBatteryThreshold") } }
    var fullChargeAlert: Bool { didSet { store.set(fullChargeAlert, forKey: "fullChargeAlert") } }
    var peekDuration: Double { didSet { store.set(peekDuration, forKey: "peekDuration") } }

    // MARK: Charging
    var dynamicCharging: Bool { didSet { store.set(dynamicCharging, forKey: "dynamicCharging") } }
    var animatedBatteryFill: Bool { didSet { store.set(animatedBatteryFill, forKey: "animatedBatteryFill") } }
    var dynamicBatteryColors: Bool { didSet { store.set(dynamicBatteryColors, forKey: "dynamicBatteryColors") } }
    var rollingBatteryPercentage: Bool { didSet { store.set(rollingBatteryPercentage, forKey: "rollingBatteryPercentage") } }
    var chargingEnergyEffect: Bool { didSet { store.set(chargingEnergyEffect, forKey: "chargingEnergyEffect") } }
    var showTimeToFull: Bool { didSet { store.set(showTimeToFull, forKey: "showTimeToFull") } }
    var chargingMilestones: Bool { didSet { store.set(chargingMilestones, forKey: "chargingMilestones") } }
    var playfulChargingMessages: Bool { didSet { store.set(playfulChargingMessages, forKey: "playfulChargingMessages") } }
    var expandedCharging: Bool { didSet { store.set(expandedCharging, forKey: "expandedCharging") } }
    var keepBatteryWhileCharging: Bool { didSet { store.set(keepBatteryWhileCharging, forKey: "keepBatteryWhileCharging") } }

    // MARK: Music
    var showNowPlaying: Bool { didSet { store.set(showNowPlaying, forKey: "showNowPlaying") } }
    var showMusicActivity: Bool { didSet { store.set(showMusicActivity, forKey: "showMusicActivity") } }
    var visualizerMode: VisualizerMode { didSet { store.set(visualizerMode.rawValue, forKey: "visualizerMode") } }
    var tintFromArtwork: Bool { didSet { store.set(tintFromArtwork, forKey: "tintFromArtwork") } }
    var showSourceIcon: Bool { didSet { store.set(showSourceIcon, forKey: "showSourceIcon") } }

    init(store: UserDefaults = EditionStorage.preferences) {
        self.store = store
        func load<T>(_ key: String, _ fallback: T) -> T { store.object(forKey: key) as? T ?? fallback }
        hapticsEnabled = load("hapticsEnabled", Defaults.hapticsEnabled)
        soundsEnabled = load("soundsEnabled", Defaults.soundsEnabled)
        hoverSounds = load("hoverSounds", Defaults.hoverSounds)
        clickSounds = load("clickSounds", Defaults.clickSounds)
        soundVolume = load("soundVolume", Defaults.soundVolume)
        soundPitch = load("soundPitch", Defaults.soundPitch)
        openDelay = load("openDelay", Defaults.openDelay)
        closeDelay = load("closeDelay", Defaults.closeDelay)
        showCameraButton = load("showCameraButton", Defaults.showCameraButton)
        mirrorFlip = load("mirrorFlip", Defaults.mirrorFlip)
        mirrorStyle = MirrorStyle(rawValue: load("mirrorStyle", "")) ?? Defaults.mirrorStyle
        mirrorShape = MirrorShape(rawValue: load("mirrorShape", "")) ?? Defaults.mirrorShape
        expandedWidth = load("expandedWidth", Defaults.expandedWidth)
        expandedHeight = load("expandedHeight", Defaults.expandedHeight)
        cornerRadius = load("cornerRadius", Defaults.cornerRadius)
        bounce = load("bounce", Defaults.bounce)
        animationResponse = load("animationResponse", Defaults.animationResponse)
        showShadow = load("showShadow", Defaults.showShadow)
        chargingAlert = load("chargingAlert", Defaults.chargingAlert)
        lowBatteryAlert = load("lowBatteryAlert", Defaults.lowBatteryAlert)
        lowBatteryThreshold = load("lowBatteryThreshold", Defaults.lowBatteryThreshold)
        fullChargeAlert = load("fullChargeAlert", Defaults.fullChargeAlert)
        peekDuration = load("peekDuration", Defaults.peekDuration)
        dynamicCharging = load("dynamicCharging", true)
        animatedBatteryFill = load("animatedBatteryFill", true)
        dynamicBatteryColors = load("dynamicBatteryColors", true)
        rollingBatteryPercentage = load("rollingBatteryPercentage", true)
        chargingEnergyEffect = load("chargingEnergyEffect", true)
        showTimeToFull = load("showTimeToFull", true)
        chargingMilestones = load("chargingMilestones", false)
        playfulChargingMessages = load("playfulChargingMessages", false)
        expandedCharging = load("expandedCharging", false)
        keepBatteryWhileCharging = load("keepBatteryWhileCharging", false)
        showNowPlaying = load("showNowPlaying", Defaults.showNowPlaying)
        showMusicActivity = load("showMusicActivity", Defaults.showMusicActivity)
        visualizerMode = VisualizerMode(rawValue: load("visualizerMode", "")) ?? Defaults.visualizerMode
        tintFromArtwork = load("tintFromArtwork", Defaults.tintFromArtwork)
        showSourceIcon = load("showSourceIcon", Defaults.showSourceIcon)
    }

    func resetToDefaults() {
        hapticsEnabled = Defaults.hapticsEnabled
        soundsEnabled = Defaults.soundsEnabled
        hoverSounds = Defaults.hoverSounds
        clickSounds = Defaults.clickSounds
        soundVolume = Defaults.soundVolume
        soundPitch = Defaults.soundPitch
        openDelay = Defaults.openDelay
        closeDelay = Defaults.closeDelay
        showCameraButton = Defaults.showCameraButton
        mirrorFlip = Defaults.mirrorFlip
        mirrorStyle = Defaults.mirrorStyle
        mirrorShape = Defaults.mirrorShape
        expandedWidth = Defaults.expandedWidth
        expandedHeight = Defaults.expandedHeight
        cornerRadius = Defaults.cornerRadius
        bounce = Defaults.bounce
        animationResponse = Defaults.animationResponse
        showShadow = Defaults.showShadow
        chargingAlert = Defaults.chargingAlert
        lowBatteryAlert = Defaults.lowBatteryAlert
        lowBatteryThreshold = Defaults.lowBatteryThreshold
        fullChargeAlert = Defaults.fullChargeAlert
        peekDuration = Defaults.peekDuration
        dynamicCharging = true
        animatedBatteryFill = true
        dynamicBatteryColors = true
        rollingBatteryPercentage = true
        chargingEnergyEffect = true
        showTimeToFull = true
        chargingMilestones = false
        playfulChargingMessages = false
        expandedCharging = false
        keepBatteryWhileCharging = false
        showNowPlaying = Defaults.showNowPlaying
        showMusicActivity = Defaults.showMusicActivity
        visualizerMode = Defaults.visualizerMode
        tintFromArtwork = Defaults.tintFromArtwork
        showSourceIcon = Defaults.showSourceIcon
    }
}
