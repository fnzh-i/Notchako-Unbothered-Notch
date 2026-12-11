import AppKit
import SwiftUI

enum NotchState: Equatable {
    case collapsed   // looks exactly like the hardware notch
    case peek        // wider "live activity" (e.g. charging), same height
    case expanded    // full panel on hover
}

/// All motion tuning lives here so you can tweak the "feel" in one place.
enum Motion {
    /// Opening: a touch of bounce, like the real island.
    static let open = Animation.spring(response: 0.40, dampingFraction: 0.74)
    /// Closing: faster and almost no bounce, so it "snaps home".
    static let close = Animation.spring(response: 0.34, dampingFraction: 0.92)
    /// Peek (side expansion): quick and soft.
    static let peek = Animation.spring(response: 0.36, dampingFraction: 0.80)

    /// Content fades in slightly AFTER the shape starts growing...
    static let contentIn = Animation.smooth(duration: 0.30).delay(0.07)
    /// ...and fades out BEFORE the shape shrinks.
    static let contentOut = Animation.easeOut(duration: 0.09)
}

@Observable
@MainActor
final class NotchModel {
    var state: NotchState = .collapsed
    var notchSize = CGSize(width: 185, height: 32)
    var battery: BatteryInfo?

    private var peekUntil: Date?
    private var collapseWork: DispatchWorkItem?
    private var peekWork: DispatchWorkItem?

    // MARK: Geometry for each state

    var size: CGSize {
        switch state {
        case .collapsed: notchSize
        case .peek: CGSize(width: notchSize.width + 160, height: notchSize.height)
        case .expanded: CGSize(width: max(notchSize.width + 260, 460), height: notchSize.height + 128)
        }
    }

    /// Small outward "ears" at the top corners that blend into the menu bar.
    var topRadius: CGFloat { state == .expanded ? 14 : 6 }
    var bottomRadius: CGFloat { state == .expanded ? 30 : 12 }

    // MARK: Hover

    func hoverBegan() {
        collapseWork?.cancel(); collapseWork = nil
        guard state != .expanded else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        withAnimation(Motion.open) { state = .expanded }
    }

    func hoverEnded() {
        guard state == .expanded, collapseWork == nil else { return }
        // Small grace period so brushing past the edge doesn't flicker it shut.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.collapseWork = nil
            withAnimation(Motion.close) { self.state = self.isPeeking ? .peek : .collapsed }
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    // MARK: Live activities

    private var isPeeking: Bool { (peekUntil ?? .distantPast) > Date() }

    func updateBattery(_ info: BatteryInfo, plugChanged: Bool) {
        battery = info
        if plugChanged && info.isPluggedIn { showPeek(for: 2.5) }
    }

    func showPeek(for seconds: TimeInterval) {
        peekUntil = Date().addingTimeInterval(seconds)
        if state == .collapsed { withAnimation(Motion.peek) { state = .peek } }
        peekWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .peek else { return }
            withAnimation(Motion.close) { self.state = .collapsed }
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
