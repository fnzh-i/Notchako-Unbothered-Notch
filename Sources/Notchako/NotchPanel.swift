import AppKit
import SwiftUI
import Observation

/// Borderless, transparent panel that floats above the menu bar on every Space.
final class NotchPanel: NSPanel {
    var onKeyboardEscape: (() -> Bool)?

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

    override func cancelOperation(_ sender: Any?) {
        if onKeyboardEscape?() != true { super.cancelOperation(sender) }
    }

    override func sendEvent(_ event: NSEvent) {
        // Only the explicitly focused panel's local Escape; no global key
        // monitor, accessibility trust, Input Monitoring or event tap.
        if isKeyWindow && event.type == .keyDown && event.keyCode == 53,
           onKeyboardEscape?() == true { return }
        super.sendEvent(event)
    }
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
    /// The canvas changes only with display topology, never per animation.
    private let model: NotchModel
    private let panel = NotchPanel()
    private var monitors: [Any] = []
    private var isHovering = false
    private var placement: PanelPlacement?
    private var screenObserver: NSObjectProtocol?
    private var keyObserver: NSObjectProtocol?
    /// Drag pasteboard count at the last mouse-down: if it changes during a
    /// drag, a file (not just the mouse) is being dragged.
    private var dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount

    init(model: NotchModel) {
        self.model = model
        let host = FirstClickHostingView(rootView: NotchView(model: model))
        host.sizingOptions = []            // skip auto-layout size work
        panel.contentView = host
        panel.onKeyboardEscape = { [weak model] in model?.endKeyboardSession() ?? false }
        model.capturePresentationChanged = { [weak self] allowed in self?.setCapturePresentation(allowed: allowed) }
        reposition()
        setCapturePresentation(allowed: model.captureAvailability.isAllowed)
        model.releaseKeyboard = { [weak self] in self?.releaseKeyboard() }
        model.chargingGeometryChanged = { [weak self] in self?.reconcileGeometryHover() }
        observeGeometry()

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.reposition() } }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                             object: panel, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Let an app-owned modal (for example, a file picker) take
                // focus without discarding the underlying keyboard session.
                guard let self, !self.panel.isKeyWindow, NSApp.modalWindow == nil else { return }
                _ = self.model.endKeyboardSession()
            }
        }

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
        let displays = NSScreen.screens.enumerated().compactMap { index, screen -> PanelDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return PanelDisplay(id: number.uint32Value, frame: screen.frame,
                                visibleFrame: screen.visibleFrame, topInset: screen.safeAreaInsets.top,
                                auxiliaryLeft: screen.auxiliaryTopLeftArea,
                                auxiliaryRight: screen.auxiliaryTopRightArea,
                                isPrimary: index == 0)
        }
        guard let next = PanelPlacement.select(displays, previousID: placement?.displayID) else {
            placement = nil
            model.setCaptureBlocked(true, for: .noDisplay)
            setCapturePresentation(allowed: false)
            return
        }
        placement = next
        model.notchSize = next.notchSize
        model.panelConstraints = next.constraints
        if panel.frame != next.frame { panel.setFrame(next.frame, display: true) }
        model.setCaptureBlocked(false, for: .noDisplay)
        reconcileGeometryHover()
    }

    /// Explicit keyboard/menu activation only. Mouse hover retains ordinary
    /// nonactivating behavior; the panel window never changes its edition.
    var canOpenKeyboardDestination: Bool { placement != nil && model.captureAvailability.isAllowed }

    @discardableResult
    func openKeyboardDestination(_ destination: NotchEntryDestination) -> Bool {
        guard canOpenKeyboardDestination, model.openFromKeyboard(destination) else { return false }
        panel.becomesKeyOnlyIfNeeded = false
        panel.ignoresMouseEvents = !containsPointer(NSEvent.mouseLocation)
        panel.makeKeyAndOrderFront(nil)
        if let host = panel.contentView { panel.makeFirstResponder(host) }
        let request = model.keyboardEntryGeneration
        // Settings owns its selected-tab focus request. For other pages,
        // choose the first native key view after the new content is mounted.
        if destination != .settings {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panel.isKeyWindow, self.model.keyboardSessionActive,
                      self.model.keyboardEntryGeneration == request else { return }
                self.panel.selectNextKeyView(nil)
            }
        }
        return true
    }

    private func setCapturePresentation(allowed: Bool) {
        isHovering = false
        panel.ignoresMouseEvents = true
        if !allowed { panel.becomesKeyOnlyIfNeeded = true }
        if allowed && placement != nil { panel.orderFrontRegardless() }
        else { panel.orderOut(nil) }
    }

    /// Observe every model size/radius transition (including preference and
    /// settings measurements), without adding a poll timer or event monitor.
    private func observeGeometry() {
        withObservationTracking {
            _ = model.size
            _ = model.topRadius
            _ = model.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.reconcileGeometryHover()
                self?.observeGeometry()
            }
        }
    }

    private func containsPointer(_ point: CGPoint) -> Bool {
        guard let placement else { return false }
        return PanelHitRegion(canvas: placement.frame, bodySize: model.size,
                              hardwareHeight: model.notchSize.height, ear: model.topRadius,
                              expanded: model.state == .expanded).contains(point)
    }

    /// Geometry may shrink under a stationary pointer. Release the old
    /// intercepting area, but never manufacture an entry or camera action.
    private func reconcileGeometryHover() {
        guard model.captureAvailability.isAllowed, isHovering,
              !containsPointer(NSEvent.mouseLocation) else { return }
        isHovering = false
        panel.ignoresMouseEvents = true
        model.hoverEnded()
    }

    private func clickedOutside() {
        guard model.isSticky, !containsPointer(NSEvent.mouseLocation) else { return }
        model.clickedOutside()
    }

    /// If you typed in the notch, hand the keyboard back to the app in front.
    private func releaseKeyboard() {
        panel.becomesKeyOnlyIfNeeded = true
        guard panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        if model.captureAvailability.isAllowed && placement != nil { panel.orderFrontRegardless() }
    }

    private func mouseUp() {
        // Latch the fresh location before the model decides whether to close.
        mouseMoved(dragging: false)
        model.mouseUp()
    }

    private func mouseMoved(dragging: Bool = false) {
        guard model.captureAvailability.isAllowed, panel.isVisible else { return }
        let p = NSEvent.mouseLocation
        // The settled body may extend far below the hardware strip.
        let inside = containsPointer(p)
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
    deinit {
        monitors.forEach(NSEvent.removeMonitor)
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
    }

}
