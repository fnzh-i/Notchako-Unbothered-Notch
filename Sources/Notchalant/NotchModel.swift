import AppKit
import SwiftUI

enum NotchState: Equatable {
    case collapsed   // looks exactly like the hardware notch
    case peek        // wider "live activity" (e.g. charging), same height
    case expanded    // full panel on hover
}

enum ExpandedPage: Equatable { case home, mirror }

enum PeekKind: Equatable { case charging, lowBattery, fullyCharged }

/// Content fade timing (the shape's springs come from Preferences).
enum Motion {
    /// Content fades in slightly AFTER the shape starts growing...
    static let contentIn = Animation.smooth(duration: 0.30).delay(0.07)
    /// ...and fades out BEFORE the shape shrinks.
    static let contentOut = Animation.easeOut(duration: 0.09)
}

@Observable
@MainActor
final class NotchModel {
    let prefs: Preferences
    let camera = CameraController()

    var state: NotchState = .collapsed
    var page: ExpandedPage = .home
    var peekKind: PeekKind = .charging
    var notchSize = CGSize(width: 185, height: 32)
    var battery: BatteryInfo?

    @ObservationIgnored private var peekUntil: Date?
    @ObservationIgnored private var openWork: DispatchWorkItem?
    @ObservationIgnored private var collapseWork: DispatchWorkItem?
    @ObservationIgnored private var peekWork: DispatchWorkItem?

    init(prefs: Preferences) {
        self.prefs = prefs
    }

    // MARK: Springs (tunable in Settings → Notch)

    /// Opening: a touch of bounce, like the real island.
    var openAnimation: Animation {
        .spring(response: prefs.animationResponse, dampingFraction: 1 - prefs.bounce)
    }
    /// Closing: faster and almost no bounce, so it "snaps home".
    var closeAnimation: Animation {
        .spring(response: prefs.animationResponse * 0.85, dampingFraction: 0.92)
    }
    var peekAnimation: Animation {
        .spring(response: prefs.animationResponse * 0.9, dampingFraction: 0.80)
    }

    // MARK: Geometry for each state

    var size: CGSize {
        switch state {
        case .collapsed:
            return notchSize
        case .peek:
            return CGSize(width: notchSize.width + 160, height: notchSize.height)
        case .expanded:
            let width = max(notchSize.width + 200, prefs.expandedWidth)
            let body = page == .mirror ? Preferences.mirrorHeight : prefs.expandedHeight
            return CGSize(width: width, height: notchSize.height + body)
        }
    }

    /// Small outward "ears" at the top corners that blend into the menu bar.
    var topRadius: CGFloat { state == .expanded ? 14 : 6 }
    var bottomRadius: CGFloat { state == .expanded ? prefs.cornerRadius : 12 }

    // MARK: Hover

    func hoverBegan() {
        collapseWork?.cancel(); collapseWork = nil
        guard state != .expanded, openWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.openWork = nil
            self.expand()
        }
        openWork = work
        if prefs.openDelay <= 0 {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + prefs.openDelay, execute: work)
        }
    }

    func hoverEnded() {
        openWork?.cancel(); openWork = nil
        guard state == .expanded, collapseWork == nil else { return }
        scheduleCollapse(after: prefs.closeDelay)
    }

    private func expand() {
        if prefs.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        withAnimation(openAnimation) { state = .expanded }
    }

    private func scheduleCollapse(after delay: Double) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.collapseWork = nil
            withAnimation(self.closeAnimation) {
                self.state = self.isPeeking ? .peek : .collapsed
                self.page = .home
            }
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func show(_ page: ExpandedPage) {
        withAnimation(openAnimation) { self.page = page }
    }

    /// Used by Settings so you can see changes without hovering the notch.
    func preview() {
        collapseWork?.cancel(); collapseWork = nil
        withAnimation(openAnimation) { state = .expanded }
        scheduleCollapse(after: 1.8)
    }

    // MARK: Notifications (live activities)

    private var isPeeking: Bool { (peekUntil ?? .distantPast) > Date() }

    func updateBattery(_ info: BatteryInfo, plugChanged: Bool) {
        let previous = battery
        battery = info
        guard let previous else { return }           // first reading at launch: no alerts
        let threshold = prefs.lowBatteryThreshold
        if plugChanged && info.isPluggedIn && prefs.chargingAlert {
            showPeek(.charging)
        } else if prefs.lowBatteryAlert, !info.isPluggedIn,
                  info.percent <= threshold, previous.percent > threshold {
            showPeek(.lowBattery)
        } else if prefs.fullChargeAlert, info.isPluggedIn,
                  info.percent == 100, previous.percent < 100 {
            showPeek(.fullyCharged)
        }
    }

    func showPeek(_ kind: PeekKind) {
        peekKind = kind
        let seconds = prefs.peekDuration
        peekUntil = Date().addingTimeInterval(seconds)
        if state == .collapsed { withAnimation(peekAnimation) { state = .peek } }
        peekWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .peek else { return }
            withAnimation(self.closeAnimation) { self.state = .collapsed }
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
