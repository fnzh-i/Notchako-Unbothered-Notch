import AppKit
import SwiftUI

/// Borderless, transparent panel that floats above the menu bar on every Space.
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .mainMenu + 3
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        ignoresMouseEvents = true   // clicks pass through until you hover the notch
        isReleasedWhenClosed = false
        // Only takes the keyboard when you click into a text box (notes, names),
        // never for plain buttons, so your other app keeps its typing focus.
        becomesKeyOnlyIfNeeded = true
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Lets buttons respond on the first click without activating the app.
final class FirstClickHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchPanelController {
    #if DIRECT_DISTRIBUTION
    func hideForEditionHandoff() { setCapturePresentation(allowed: false) }
    #endif
    /// The window never resizes. It's sized for the biggest state once, and
    /// only the SwiftUI shape inside animates. Resizing an NSWindow every
    /// frame is the #1 cause of janky notch apps.
    private static let canvas = CGSize(width: 760, height: 460)

    private let model: NotchModel
    private let panel = NotchPanel()
    private var monitors: [Any] = []
    private var isHovering = false
    private var centerX: CGFloat = 0
    private var topY: CGFloat = 0
    /// Drag pasteboard count at the last mouse-down: if it changes during a
    /// drag, a file (not just the mouse) is being dragged.
    private var dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount

    init(model: NotchModel) {
        self.model = model
        let host = FirstClickHostingView(rootView: NotchView(model: model))
        host.sizingOptions = []            // skip auto-layout size work
        panel.contentView = host
        model.capturePresentationChanged = { [weak self] allowed in self?.setCapturePresentation(allowed: allowed) }
        reposition()
        setCapturePresentation(allowed: model.captureAvailability.isAllowed)
        model.releaseKeyboard = { [weak self] in self?.releaseKeyboard() }
        model.chargingGeometryChanged = { [weak self] in self?.reconcileChargingHover() }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reposition() } }

        // Event-driven hover detection (no timers). Global = other apps are
        // in front; local = the mouse is over our own panel.
        let handler: (NSEvent) -> Void = { [weak self] e in
            let dragging = e.type == .leftMouseDragged
            MainActor.assumeIsolated { self?.mouseMoved(dragging: dragging) }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) {
            monitors.append(g)
        }
        // Clicking anywhere outside the open Settings closes it.
        if let c = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
                self?.clickedOutside()
            }
        }) {
            monitors.append(c)
        }
        let up: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.mouseUp() } }
        if let u = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: up) { monitors.append(u) }
        if let u = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .leftMouseDown], handler: { [weak self] e in
            if e.type == .leftMouseUp { up(e) } else {
                MainActor.assumeIsolated { self?.dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount }
            }
            return e
        }) { monitors.append(u) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .mouseExited], handler: { e in
            handler(e); return e
        }) {
            monitors.append(l)
        }
    }

    private func reposition() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })
                ?? NSScreen.main ?? NSScreen.screens.first else {
            model.setCaptureBlocked(true, for: .noDisplay)
            setCapturePresentation(allowed: false)
            return
        }
        let f = screen.frame
        if screen.safeAreaInsets.top > 0 {
            let left = screen.auxiliaryTopLeftArea?.width ?? 0
            let right = screen.auxiliaryTopRightArea?.width ?? 0
            model.notchSize = CGSize(width: f.width - left - right, height: screen.safeAreaInsets.top)
        } else {
            // No hardware notch (external display / older Mac): draw a fake one.
            model.notchSize = CGSize(width: 190, height: max(f.maxY - screen.visibleFrame.maxY, 24))
        }
        centerX = f.midX
        topY = f.maxY
        let c = Self.canvas
        panel.setFrame(NSRect(x: f.midX - c.width / 2, y: f.maxY - c.height,
                              width: c.width, height: c.height), display: true)
        model.setCaptureBlocked(false, for: .noDisplay)
    }

    private func setCapturePresentation(allowed: Bool) {
        isHovering = false
        panel.ignoresMouseEvents = true
        if allowed { panel.orderFrontRegardless() }
        else { panel.orderOut(nil) }
    }

    /// The area that counts as "on the notch" right now.
    private func hotRect() -> NSRect {
        let s: CGSize = model.state == .expanded
            ? CGSize(width: model.size.width + 2 * model.topRadius, height: model.size.height)
            : CGSize(width: model.size.width + 24, height: model.notchSize.height + 6)
        return NSRect(x: centerX - s.width / 2, y: topY - s.height, width: s.width, height: s.height + 2)
    }

    /// An automatic battery contraction may remove a wing under a stationary
    /// pointer. Release that old hit area without opening under a new pointer.
    private func reconcileChargingHover() {
        guard model.captureAvailability.isAllowed, isHovering, !hotRect().contains(NSEvent.mouseLocation) else { return }
        isHovering = false
        panel.ignoresMouseEvents = true
        model.hoverEnded()
    }

    private func clickedOutside() {
        guard model.isSticky, !hotRect().contains(NSEvent.mouseLocation) else { return }
        model.clickedOutside()
    }

    /// If you typed in the notch, hand the keyboard back to the app in front.
    private func releaseKeyboard() {
        guard panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        if model.captureAvailability.isAllowed { panel.orderFrontRegardless() }
    }

    private func mouseUp() {
        model.mouseUp()
        // The mouse may have ended up somewhere else during the drag.
        mouseMoved(dragging: false)
    }

    private func mouseMoved(dragging: Bool = false) {
        guard model.captureAvailability.isAllowed, panel.isVisible else { return }
        let p = NSEvent.mouseLocation
        // Cheap early exit: ignore anything far from the top of the screen.
        if !isHovering && p.y < topY - 60 && !model.isSticky { return }

        let inside = hotRect().contains(p)
        // Dragging a file onto the notch opens the shelf.
        if inside && dragging && NSPasteboard(name: .drag).changeCount != dragCountAtMouseDown
            && model.page != .shelf {
            isHovering = true
            panel.ignoresMouseEvents = false
            model.fileDragEntered()
            return
        }
        guard inside != isHovering else { return }
        isHovering = inside
        panel.ignoresMouseEvents = !inside
        inside ? model.hoverBegan() : model.hoverEnded()
    }
}
