import Foundation
import CoreGraphics

/// Value-only inputs let display topology and panel hit tests run without
/// querying NSScreen, opening windows, or changing the user's displays.
struct PanelDisplay: Equatable {
    let id: UInt32
    let frame: CGRect
    let visibleFrame: CGRect
    let topInset: CGFloat
    let auxiliaryLeft: CGRect?
    let auxiliaryRight: CGRect?
    let isPrimary: Bool
}

struct PanelConstraints: Equatable {
    static let desktop = PanelConstraints(canvas: CGSize(width: 760, height: 460))
    let canvas: CGSize
    /// Reserve the widest settled ears; never enlarge the standard desktop.
    var maxBodyWidth: CGFloat { max(0, min(730, canvas.width - 28)) }
    var maxHeight: CGFloat { canvas.height }
    func bodyHeight(notchHeight: CGFloat) -> CGFloat { max(0, maxHeight - notchHeight) }
    func clamp(_ size: CGSize) -> CGSize {
        CGSize(width: size.width.isFinite ? max(0, min(size.width, maxBodyWidth)) : maxBodyWidth,
               height: size.height.isFinite ? max(0, min(size.height, maxHeight)) : maxHeight)
    }
}

struct PanelPlacement: Equatable {
    let displayID: UInt32
    let frame: CGRect
    let notchSize: CGSize
    let hardwareNotch: Bool

    var constraints: PanelConstraints { PanelConstraints(canvas: frame.size) }

    /// The existing preference is a hardware notch, otherwise a drawn notch
    /// on the primary display. Keep the previous display within that tier.
    static func select(_ displays: [PanelDisplay], previousID: UInt32?) -> PanelPlacement? {
        let valid = displays.compactMap { display in placement(display).map { ($0, display.isPrimary) } }
        let hardware = valid.filter { $0.0.hardwareNotch }
        let tier = hardware.isEmpty ? valid : hardware
        return tier.first { $0.0.displayID == previousID }?.0
            ?? tier.first { $0.1 }?.0
            ?? tier.first?.0
    }

    private static func placement(_ display: PanelDisplay) -> PanelPlacement? {
        let f = display.frame, visible = display.visibleFrame
        guard finite(f), finite(visible), f.width > 0, f.height > 0,
              visible.width > 0, visible.height > 0 else { return nil }
        let visibleBottom = max(f.minY, min(f.maxY, visible.minY))
        var center = f.midX
        var gap = min(190, f.width * 0.5)
        let top = display.topInset.isFinite ? max(0, display.topInset) : 0
        var notchHeight = min(60, max(24, f.maxY - visible.maxY))
        var hardware = false
        if top > 0 && top <= 100 {
            notchHeight = max(24, top)
            // Both auxiliary areas must be real, inside the same screen,
            // and leave a plausible gap. Missing areas do not imply a
            // hardware notch spanning the entire display.
            if let left = display.auxiliaryLeft, let right = display.auxiliaryRight,
               finite(left), finite(right), left.width > 0, right.width > 0,
               left.height > 0, right.height > 0,
               left.minX >= f.minX, right.maxX <= f.maxX,
               left.maxX < right.minX,
               left.maxY <= f.maxY + 1, right.maxY <= f.maxY + 1,
               left.maxY >= f.maxY - top - 1, right.maxY >= f.maxY - top - 1 {
                let measured = right.minX - left.maxX
                if (72...360).contains(measured) && measured <= f.width * 0.55 {
                    gap = measured
                    center = (left.maxX + right.minX) / 2
                    hardware = true
                }
            }
        }
        let width = min(PanelConstraints.desktop.canvas.width, 2 * min(center - f.minX, f.maxX - center))
        let height = min(PanelConstraints.desktop.canvas.height, f.maxY - visibleBottom)
        // A window below the minimum usable controls/expanded mirror/edit
        // row size is not a viable presentation. Avoid an invisible, clipped
        // panel intercepting input or starting capture.
        let constraints = PanelConstraints(canvas: CGSize(width: width, height: height))
        guard constraints.maxBodyWidth >= max(400, gap + 210),
              constraints.bodyHeight(notchHeight: notchHeight) >= 208 else { return nil }
        return PanelPlacement(displayID: display.id,
                              frame: CGRect(x: center - width / 2, y: f.maxY - height,
                                            width: width, height: height),
                              notchSize: CGSize(width: gap, height: notchHeight),
                              hardwareNotch: hardware)
    }

    private static func finite(_ rect: CGRect) -> Bool {
        [rect.minX, rect.minY, rect.maxX, rect.maxY, rect.width, rect.height].allSatisfy(\.isFinite)
    }
}

/// Settled visible body, plus the small ears only near the top edge.
/// A compact hardware strip has six points of hover tolerance; an extended
/// charging/NotchWho banner uses its actual full body height.
struct PanelHitRegion {
    let canvas: CGRect
    let bodySize: CGSize
    let hardwareHeight: CGFloat
    let ear: CGFloat
    let expanded: Bool

    func contains(_ point: CGPoint) -> Bool {
        let cx = canvas.midX, top = canvas.maxY
        let slop: CGFloat = !expanded && bodySize.height <= hardwareHeight ? 6 : 0
        let body = CGRect(x: cx - bodySize.width / 2, y: top - bodySize.height - slop,
                          width: bodySize.width, height: bodySize.height + slop)
        let ears = CGRect(x: cx - bodySize.width / 2 - ear, y: top - min(ear, bodySize.height),
                          width: bodySize.width + 2 * ear, height: min(ear, bodySize.height))
        // CoreGraphics rectangles are half-open at the upper edge; the
        // topmost pointer position is still on this screen's notch strip.
        func containsIncludingTop(_ rect: CGRect) -> Bool {
            point.x >= rect.minX && point.x < rect.maxX &&
            point.y >= rect.minY && point.y <= rect.maxY
        }
        return containsIncludingTop(canvas) &&
            (containsIncludingTop(body) || containsIncludingTop(ears))
    }
}

/// Cancellable timer identities and current eligibility, rather than relying
/// on an already-dispatched closure being cancelled by the OS in time.
struct HoverDelayPolicy {
    enum Action: Equatable { case open, close }
    struct Facts {
        var allowed: Bool
        var expanded: Bool
        var hovering: Bool
        var sticky: Bool
        var draggingOut: Bool

        func allows(_ action: Action) -> Bool {
            guard allowed else { return false }
            switch action {
            case .open: return hovering && !expanded
            case .close: return expanded && !hovering && !sticky && !draggingOut
            }
        }
    }
    private var generation: UInt64 = 0
    private var open: UInt64?
    private var close: UInt64?

    mutating func request(_ action: Action) -> UInt64 {
        generation &+= 1
        switch action { case .open: open = generation; case .close: close = generation }
        return generation
    }
    mutating func cancel(_ action: Action) {
        switch action { case .open: open = nil; case .close: close = nil }
    }
    mutating func consume(_ action: Action, token: UInt64, facts: Facts) -> Bool? {
        let current: UInt64? = action == .open ? open : close
        guard current == token else { return nil }
        cancel(action)
        return facts.allows(action)
    }
}
