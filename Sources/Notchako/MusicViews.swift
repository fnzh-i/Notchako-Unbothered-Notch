import FluidMotion
import SwiftUI

extension NotchModel {
    /// Colour for the player: from the album art, or white.
    var musicAccent: Color {
        (prefs.tintFromArtwork ? nowPlaying.artworkAccent : nil) ?? .white
    }
}

/// A seek gesture/keyboard action belongs to the exact track rendered when
/// it began. Never retarget a late scrub to a replacement song/source.
struct MusicSeekIntent: Equatable {
    let track: NowPlayingInfo

    func matches(_ current: NowPlayingInfo?) -> Bool {
        guard let current else { return false }
        return current.sameTrack(as: track) && current.sourceTrackID == track.sourceTrackID
    }

    func target(fraction: Double, current: NowPlayingInfo?) -> Double? {
        guard let current, matches(current),
              let expectedDuration = track.playableDuration,
              current.playableDuration == expectedDuration,
              fraction.isFinite else { return nil }
        return NowPlayingTiming.fraction(fraction) * expectedDuration
    }

    @MainActor func sendIfCurrent(fraction: Double, player: NowPlayingController) {
        guard let seconds = target(fraction: fraction, current: player.info) else { return }
        player.seek(to: seconds)
    }

    func adjustedFraction(elapsed: Double, step: Double) -> Double? {
        let next = elapsed + step
        guard let duration = track.playableDuration, elapsed.isFinite, step.isFinite, next.isFinite else { return nil }
        return NowPlayingTiming.fraction(next / duration)
    }
}

// MARK: - Expanded player

struct MusicPlayerView: View {
    let model: NotchModel
    let artSize: CGFloat

    var body: some View {
        let player = model.nowPlaying
        if let info = player.info {
            let accent = model.musicAccent
            GeometryReader { geometry in
                HStack(spacing: 14) {
                    // Keep the controls rather than compress them out of the
                    // card when a saved widget is narrow. Artwork is optional.
                    if geometry.size.width >= artSize + 14 + 150 {
                        Artwork(image: player.artwork, appIcon: model.prefs.showSourceIcon ? player.appIcon : nil,
                                size: artSize, playing: info.playing)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            FluidTextTransition(info.title)
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                                .lineLimit(1)
                            Text(subtitle(info))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        AudioBars(model: model, color: accent, barWidth: 3.5, height: 22)
                    }

                    if let duration = info.playableDuration {
                        ProgressRow(info: info, duration: duration, accent: accent, isSnapshot: model.isSnapshot,
                                    enabled: model.capturePresentationAllowed) { intent, fraction in
                            guard model.capturePresentationAllowed else { return }
                            // Both reads and send are synchronous on MainActor.
                            intent.sendIfCurrent(fraction: fraction, player: player)
                        }
                    }

                    Controls(model: model, info: info, accent: accent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func subtitle(_ info: NowPlayingInfo) -> String {
        if !info.artist.isEmpty { return info.artist }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: info.appBundleID)
        return url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? ""
    }
}

private struct Artwork: View {
    let image: NSImage?
    let appIcon: NSImage?
    let size: CGFloat
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.32, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.white.opacity(0.08))
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
            // Paused: the art relaxes slightly, like Apple Music.
            .scaleEffect(playing || reduceMotion ? 1 : 0.92)
            .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.7), value: playing)

            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .frame(width: size * 0.3, height: size * 0.3)
                    .offset(x: size * 0.08, y: size * 0.08)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct ProgressRow: View {
    let info: NowPlayingInfo
    let duration: Double
    let accent: Color
    let isSnapshot: Bool
    let enabled: Bool
    let seek: (MusicSeekIntent, Double) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool

    private struct Scrub {
        let intent: MusicSeekIntent
        var fraction: Double
    }
    @State private var scrub: Scrub?

    var body: some View {
        // Ticks twice a second only while the player is on screen.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = info.elapsed(at: context.date) ?? 0
            let visibleScrub = scrub.flatMap { $0.intent.target(fraction: $0.fraction, current: info) == nil ? nil : $0.fraction }
            let fraction = visibleScrub ?? NowPlayingTiming.fraction(elapsed / duration)
            HStack(spacing: 8) {
                WidgetDigits(text: Self.time(fraction * duration), isSnapshot: isSnapshot)
                GeometryReader { g in
                    let thickness: CGFloat = visibleScrub == nil || reduceMotion ? 4 : 7
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.15))
                        Capsule().fill(accent).frame(width: min(g.size.width, max(g.size.width * fraction, thickness)))
                    }
                    .frame(height: thickness)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged {
                            guard enabled, !isSnapshot, g.size.width > 0 else { return }
                            let f = NowPlayingTiming.fraction(Double($0.location.x / g.size.width))
                            if scrub == nil { scrub = Scrub(intent: MusicSeekIntent(track: info), fraction: f) }
                            else { scrub?.fraction = f }
                        }
                        .onEnded { _ in
                            defer { scrub = nil }
                            if enabled, !isSnapshot, let scrub { seek(scrub.intent, scrub.fraction) }
                        })
                    .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.65), value: visibleScrub == nil)
                }
                .frame(height: 18)
                .focusable(enabled && !isSnapshot)
                .focused($focused)
                .overlay {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(focused ? 0.8 : 0), lineWidth: 1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .onMoveCommand { direction in
                    switch direction {
                    case .left, .down: adjust(elapsed: elapsed, step: -5)
                    case .right, .up: adjust(elapsed: elapsed, step: 5)
                    @unknown default: break
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(Self.time(fraction * duration)) of \(Self.time(duration))")
                .accessibilityHint("Adjust by five seconds")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: adjust(elapsed: elapsed, step: 5)
                    case .decrement: adjust(elapsed: elapsed, step: -5)
                    @unknown default: break
                    }
                }
                .disabled(!enabled || isSnapshot)
                WidgetDigits(text: "-" + Self.time(duration - fraction * duration), isSnapshot: isSnapshot)
            }
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
        }
        .onDisappear { scrub = nil }
    }

    private func adjust(elapsed: Double, step: Double) {
        guard enabled, !isSnapshot else { return }
        let intent = MusicSeekIntent(track: info)
        if let fraction = intent.adjustedFraction(elapsed: elapsed, step: step) { seek(intent, fraction) }
    }

    static func time(_ seconds: Double) -> String {
        NowPlayingTiming.displayTime(seconds)
    }
}

private struct Controls: View {
    let model: NotchModel
    let info: NowPlayingInfo
    let accent: Color

    var body: some View {
        GeometryReader { geometry in
            let width = max(150, min(230, geometry.size.width))
            if model.isSnapshot {
                row.frame(width: width).frame(maxWidth: .infinity)
            } else {
                // One stable native control subtree; scroll only when its
                // real minimum width exceeds the available card.
                ScrollView(.horizontal) {
                    row.frame(width: width)
                        .frame(minWidth: geometry.size.width, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(geometry.size.width < 150 ? .visible : .hidden)
                .accessibilityLabel("Playback controls")
            }
        }
        .frame(height: 28)
        .disabled(!model.capturePresentationAllowed && !model.isSnapshot)
    }

    private var row: some View {
        let player = model.nowPlaying
        return HStack(spacing: 0) {
            ControlButton(symbol: "shuffle", size: 12, tint: info.shuffleOn ? accent : .white.opacity(0.7),
                          enabled: info.canShuffle, help: "Shuffle") { if MusicSeekIntent(track: info).matches(player.info), model.capturePresentationAllowed { player.toggleShuffle() } }
            Spacer(minLength: 0)
            ControlButton(symbol: "backward.fill", size: 15, help: "Previous") { if MusicSeekIntent(track: info).matches(player.info), model.capturePresentationAllowed { player.previousTrack() } }
            Spacer(minLength: 0)
            ControlButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 21,
                          help: info.playing ? "Pause" : "Play") { if MusicSeekIntent(track: info).matches(player.info), model.capturePresentationAllowed { player.togglePlayPause() } }
            Spacer(minLength: 0)
            ControlButton(symbol: "forward.fill", size: 15, help: "Next") { if MusicSeekIntent(track: info).matches(player.info), model.capturePresentationAllowed { player.nextTrack() } }
            Spacer(minLength: 0)
            ControlButton(symbol: info.repeatMode == 2 ? "repeat.1" : "repeat", size: 12,
                          tint: (info.repeatMode ?? 1) != 1 ? accent : .white.opacity(0.7),
                          enabled: info.canRepeat, help: "Repeat") { if MusicSeekIntent(track: info).matches(player.info), model.capturePresentationAllowed { player.cycleRepeat() } }
        }
        .frame(maxWidth: 230)
    }
}

private struct ControlButton: View {
    let symbol: String
    let size: CGFloat
    var tint: Color = .white
    var enabled = true
    let help: String
    let action: () -> Void
    @State private var hovering = false
    @State private var bounce = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            Sounds.play(.press)
            if !reduceMotion { bounce += 1 }
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: bounce)
                .frame(width: 30, height: 28)
                .background(Circle().fill(.white.opacity(hovering ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .opacity(enabled ? 1 : 0.3)
        .disabled(!enabled)
        .onHover { hovering = $0; if $0 { Sounds.play(.hover) } }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Closed-notch live activity

/// While music plays and the notch is closed: album art on the left wing,
/// bouncing bars on the right wing.
struct MusicActivityView: View {
    let model: NotchModel

    var body: some View {
        let wing = model.notchSize.height
        HStack(spacing: 0) {
            Group {
                if let art = model.nowPlaying.artwork {
                    Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(model.musicAccent)
                }
            }
            .frame(width: wing - 12, height: wing - 12)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .frame(width: wing)

            Spacer(minLength: model.notchSize.width)

            AudioBars(model: model, color: model.musicAccent, barWidth: 2.5, height: wing * 0.42)
                .frame(width: wing)
        }
        .padding(.horizontal, 6)
    }
}
