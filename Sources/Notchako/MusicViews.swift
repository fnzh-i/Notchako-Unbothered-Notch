import FluidMotion
import SwiftUI

extension NotchModel {
    /// Colour for the player: from the album art, or white.
    var musicAccent: Color {
        (prefs.tintFromArtwork ? nowPlaying.artworkAccent : nil) ?? .white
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
            HStack(spacing: 14) {
                Artwork(image: player.artwork, appIcon: model.prefs.showSourceIcon ? player.appIcon : nil,
                        size: artSize, playing: info.playing)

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
                        ProgressRow(info: info, duration: duration, accent: accent, isSnapshot: model.isSnapshot) { player.seek(to: $0) }
                    }

                    Controls(model: model, info: info, accent: accent)
                }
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
            .scaleEffect(playing ? 1 : 0.92)
            .animation(.spring(response: 0.45, dampingFraction: 0.7), value: playing)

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
    let seek: (Double) -> Void
    @State private var dragFraction: Double?

    var body: some View {
        // Ticks twice a second only while the player is on screen.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = info.elapsed(at: context.date) ?? 0
            let fraction = dragFraction ?? NowPlayingTiming.fraction(elapsed / duration)
            HStack(spacing: 8) {
                WidgetDigits(text: Self.time(fraction * duration), isSnapshot: isSnapshot)
                GeometryReader { g in
                    let thickness: CGFloat = dragFraction == nil ? 4 : 7
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.15))
                        Capsule().fill(accent).frame(width: max(g.size.width * fraction, thickness))
                    }
                    .frame(height: thickness)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { dragFraction = g.size.width > 0 ? NowPlayingTiming.fraction(Double($0.location.x / g.size.width)) : nil }
                        .onEnded { _ in
                            if let f = dragFraction { seek(f * duration) }
                            dragFraction = nil
                        })
                    .animation(.spring(response: 0.25, dampingFraction: 0.65), value: dragFraction == nil)
                }
                .frame(height: 12)
                WidgetDigits(text: "-" + Self.time(duration - fraction * duration), isSnapshot: isSnapshot)
            }
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
        }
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
        let player = model.nowPlaying
        HStack(spacing: 0) {
            ControlButton(symbol: "shuffle", size: 12, tint: info.shuffleOn ? accent : .white.opacity(0.7),
                          enabled: info.canShuffle, help: "Shuffle") { player.toggleShuffle() }
            Spacer(minLength: 0)
            ControlButton(symbol: "backward.fill", size: 15, help: "Previous") { player.previousTrack() }
            Spacer(minLength: 0)
            ControlButton(symbol: info.playing ? "pause.fill" : "play.fill", size: 21,
                          help: info.playing ? "Pause" : "Play") { player.togglePlayPause() }
            Spacer(minLength: 0)
            ControlButton(symbol: "forward.fill", size: 15, help: "Next") { player.nextTrack() }
            Spacer(minLength: 0)
            ControlButton(symbol: info.repeatMode == 2 ? "repeat.1" : "repeat", size: 12,
                          tint: (info.repeatMode ?? 1) != 1 ? accent : .white.opacity(0.7),
                          enabled: info.canRepeat, help: "Repeat") { player.cycleRepeat() }
        }
        .frame(maxWidth: 230)
        .frame(maxWidth: .infinity)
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

    var body: some View {
        Button {
            Sounds.play(.press)
            bounce += 1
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
        .animation(.easeOut(duration: 0.12), value: hovering)
        .help(help)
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
