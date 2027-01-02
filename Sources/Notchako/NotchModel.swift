import AppKit
import SwiftUI
#if NOTCHWHO_EXTENSION
import NotchWhoContract
#endif

enum NotchState: Equatable {
    case collapsed   // looks exactly like the hardware notch
    case peek        // wider "live activity" (e.g. charging), same height
    case expanded    // full panel on hover
}

enum ExpandedPage: Equatable { case home, mirror, settings, shelf }

/// Keyboard/status entry destinations deliberately exclude the camera.
enum NotchEntryDestination: Equatable {
    case home, settings, shelf
    var page: ExpandedPage {
        switch self { case .home: .home; case .settings: .settings; case .shelf: .shelf }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", notch = "Notch", music = "Music", sounds = "Sounds", alerts = "Alerts", about = "About"
    #if EXTENSION_HOST
    case extensions = "Extensions"
    #endif
    var id: Self { self }

    /// First-frame estimate until SwiftUI reports the actual content height.
    var bodyHeight: CGFloat {
        switch self {
        case .general: 386
        case .sounds: 276
        case .notch: 268
        case .alerts: 380
        case .music:
            #if EXTENSION_HOST
            312
            #elseif APPSTORE
            344 // fits accurate music/companion disclosure at minimum width
            #else
            292
            #endif
        case .about: 400
        #if EXTENSION_HOST
        case .extensions: 340
        #endif
        }
    }
}

enum PeekKind: Equatable {
    case charging, lowBattery, fullyCharged
    #if NOTCHWHO_EXTENSION
    /// NotchWho activity: the mascot sits below the hardware notch.
    case notchWho(NotchWhoPhase)
    #endif
}

/// Monotonic timing for a single battery alert. A pending estimate can earn
/// one bounded reading window, never a fresh alert or indefinite hold.
struct BatteryPeekTiming {
    static let etaReadSeconds: TimeInterval = 1.5
    let baseDeadline: DispatchTime
    private(set) var deadline: DispatchTime
    private(set) var waitingForFirstEstimate: Bool

    init(start: DispatchTime, duration: TimeInterval, waitingForFirstEstimate: Bool) {
        baseDeadline = start + duration
        deadline = baseDeadline
        self.waitingForFirstEstimate = waitingForFirstEstimate
    }

    /// Consume the first positive ETA even when the original window is already
    /// long enough, or when the owner is no longer actually showing the banner.
    mutating func estimateResolved(at now: DispatchTime, eligible: Bool) {
        guard waitingForFirstEstimate else { return }
        waitingForFirstEstimate = false
        guard eligible, now < deadline else { return }
        deadline = max(baseDeadline, min(baseDeadline + Self.etaReadSeconds, now + Self.etaReadSeconds))
    }

    /// Losing eligibility never leaves the extra grace period active.
    mutating func withdrawEstimateWindow() {
        waitingForFirstEstimate = false
        deadline = baseDeadline
    }
}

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
    let camera: CameraController
    /// One explicit mirror request, never restored after a privacy interruption.
    private(set) var mirrorRequest: UUID?
    @ObservationIgnored private var pendingMirrorStart: UUID?
    #if EXTENSION_HOST
    /// Companion extensions: what they report, and the clients that talk to them.
    let extensions: ExtensionHost
    #endif
    #if NOTCHWHO_EXTENSION
    /// Width the NotchWho activity keeps for one session (only ever grows, so
    /// rapid phase changes never make the notch jump narrower and wider).
    private(set) var notchWhoPeekWidth: CGFloat = 0
    /// Pending "result shown long enough" contraction.
    @ObservationIgnored private var notchWhoHold: DispatchWorkItem?
    #endif
    let nowPlaying: NowPlayingController
    let shelf: ShelfStore
    /// Your saved home-page layouts (widgets and profiles).
    let layouts: LayoutStore
    /// Arranging widgets: they wiggle and the notch stays open.
    private(set) var isEditing = false
    /// Typing in a note or name: the notch stays open until you click away.
    private(set) var isTyping = false
    /// An explicit status-menu or reopen request keeps the panel available
    /// to keyboard navigation independently of pointer hover.
    private(set) var keyboardSessionActive = false
    private(set) var keyboardEntryGeneration: UInt64 = 0
    private(set) var keyboardEntryDestination: NotchEntryDestination?
    /// Gives the keyboard back to the app you were using (set by the panel).
    @ObservationIgnored var releaseKeyboard: (() -> Void)?
    /// Reconcile a stale hover target when an automatic charging resize occurs.
    @ObservationIgnored var chargingGeometryChanged: (() -> Void)?
    /// A file is being dragged over the open notch.
    var dropTargeted = false
    /// You're dragging something out of the shelf: stay open until you let go.
    @ObservationIgnored private(set) var draggingOut = false
    /// Dev tools: rendering still images.
    @ObservationIgnored var isSnapshot = false
    /// Real levels for the music bars: the built-in tap, or the Browser Live
    /// Audio extension in builds that talk to companions.
    @ObservationIgnored let audioLevels: any AudioLevelSource

    var state: NotchState = .collapsed
    var page: ExpandedPage = .home
    var settingsTab: SettingsTab = .general
    // Natural, width-dependent measurements of the actual pane contents.
    // Kept only in memory: persisted preferences never depend on a layout pass.
    private var settingsPaneHeights: [SettingsTab: CGFloat] = [:]
    static let settingsTopInset: CGFloat = 6
    static let settingsTabHeight: CGFloat = 27
    static let settingsTabGap: CGFloat = 12
    static let settingsScrollPadding: CGFloat = 2
    var settingsBottomInset: CGFloat {
        // Preserve the space inside the continuous corner even at maximum roundness.
        max(14, ceil(prefs.cornerRadius * 0.36))
    }
    var settingsChromeHeight: CGFloat {
        Self.settingsTopInset + Self.settingsTabHeight + Self.settingsTabGap
        + Self.settingsScrollPadding + settingsBottomInset
    }
    var settingsBodyHeight: CGFloat {
        let maximum = min(422, panelConstraints.bodyHeight(notchHeight: notchSize.height))
        guard let measured = settingsPaneHeights[settingsTab] else {
            return min(maximum, settingsTab.bodyHeight)
        }
        return min(maximum, max(100, ceil(measured + settingsChromeHeight)))
    }

    /// A scroll view lays out its content at its natural height, independently
    /// of the current viewport. Only the selected pane may update our size.
    func recordSettingsPaneHeight(_ height: CGFloat, for tab: SettingsTab) {
        guard state == .expanded, page == .settings, settingsTab == tab,
              height.isFinite, height > 0 else { return }
        let measured = ceil(height)
        guard settingsPaneHeights[tab] != measured else { return }
        let animation: Animation? = isSnapshot || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? nil : .smooth(duration: 0.22)
        withAnimation(animation) { settingsPaneHeights[tab] = measured }
    }
    var isHovering = false
    /// Whether the tiny mirror tile is showing the live camera.
    var tinyMirrorLive = false

    // Liquid motion: every resize bumps `liquidPulse`, which plays the
    // squash-and-stretch keyframes in NotchView.
    var liquidPulse = 0
    var liquidGrowing = true
    var peekKind: PeekKind = .charging
    var notchSize = CGSize(width: 185, height: 32)
    var panelConstraints = PanelConstraints.desktop
    var battery: BatteryInfo?
    /// The explicit Settings demo affects only the timed peek presentation.
    /// The real battery model and all notification bookkeeping remain separate.
    private(set) var chargingPreviewBattery: BatteryInfo?
    var presentationBattery: BatteryInfo? { chargingPreviewBattery ?? battery }
    var isChargingPreviewActive: Bool { chargingPreviewBattery != nil }
    /// Only a compact side-wing indication survives the transient alert deadline.
    private(set) var batteryPeekRetained = false
    private func chargingLayout(for info: BatteryInfo?) -> ChargingBannerLayout? {
        guard let info, prefs.dynamicCharging else { return nil }
        let layout = ChargingBannerLayout(info: info, prefs: prefs, expanded: prefs.expandedCharging)
        return layout.hasDetails ? layout : nil
    }

    var chargingBannerVisible: Bool {
        state == .peek && batteryOwnsPeek && !batteryPeekRetained && chargingLayout(for: presentationBattery) != nil
    }

    private func chargingShellWidth(_ layout: ChargingBannerLayout) -> CGFloat {
        layout.shellWidth(hardwareWidth: notchSize.width, edgeInset: Self.edgeInset, maximumWidth: panelConstraints.maxBodyWidth)
    }
    static let chargingBannerHeight: CGFloat = 28
    static let chargingWingWidth: CGFloat = 100
    static let chargingTransition = Animation.smooth(duration: 0.30)
    private var chargingReachedReportedLimit: Bool {
        battery?.reportedPercent == 100
    }
    private var canRetainBattery: Bool {
        !musicActive && prefs.dynamicCharging && prefs.keepBatteryWhileCharging
            && battery?.state == .charging && !chargingReachedReportedLimit
    }

    /// Music owns normal idle activity. A genuine unplugged low warning is
    /// separate and can still display briefly; charging/full alerts are not queued.
    private func allowsBatteryPeek(_ kind: PeekKind) -> Bool {
        switch kind {
        case .charging:
            return !musicActive && !chargingReachedReportedLimit && battery?.state != .fullyCharged
        case .fullyCharged:
            return !musicActive
        case .lowBattery:
            return !musicActive || (prefs.lowBatteryAlert && battery?.availability == .available
                                    && battery?.isPluggedIn == false
                                    && (battery?.reportedPercent ?? 100) <= prefs.lowBatteryThreshold)
        #if NOTCHWHO_EXTENSION
        case .notchWho: return true
        #endif
        }
    }
    private(set) var captureAvailability = CaptureAvailability()
    @ObservationIgnored var capturePresentationChanged: ((Bool) -> Void)?
    var capturePresentationAllowed: Bool { captureAvailability.isAllowed && !isSnapshot }
    /// Charging presentation uses the same aggregate visibility boundary.
    /// Its historical setter maps only the display reason for fixture use.
    var displaySleeping: Bool {
        get { !captureAvailability.isAllowed }
        set { setCaptureBlocked(newValue, for: .displaySleep) }
    }

    func setCaptureBlocked(_ blocked: Bool, for reason: CaptureBlockReason) {
        guard captureAvailability.setBlocked(blocked, for: reason) else { return }
        let allowed = captureAvailability.isAllowed
        if !allowed {
            // Fence every acquisition before changing presentation or awaiting
            // a stop callback. In particular, no stale transition may start a
            // mirror while orderOut/hand-off is still in progress.
            camera.setCaptureAllowed(false)
            audioLevels.setActive(false)
            #if EXTENSION_HOST
            extensions.setCapturePresentationAllowed(false)
            #endif
            if liveMusicSession { nowPlaying.stop() }
            pendingMirrorStart = nil
            mirrorRequest = nil
            cancelHoverOpen()
            cancelHoverClose()
            cancelChargingPreview()
            #if NOTCHWHO_EXTENSION
            notchWhoHold?.cancel(); notchWhoHold = nil
            if case .notchWho = peekKind {
                peekUntil = nil
                deferredBatteryPeek = nil
                notchWhoPeekWidth = 0
                peekKind = .charging
            }
            #endif
            // No camera or expanded private content is restored on wake.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                if state == .expanded { state = isPeeking ? .peek : .collapsed }
                if state == .peek && !isPeeking { state = .collapsed }
                page = .home
                tinyMirrorLive = false
                isEditing = false
                isTyping = false
                keyboardSessionActive = false
                keyboardEntryDestination = nil
                isHovering = false
                dropTargeted = false
                draggingOut = false
            }
            #if NOTCHWHO_EXTENSION
            updateCameraLease()
            #endif
            releaseKeyboard?()
            capturePresentationChanged?(false)
        } else {
            camera.setCaptureAllowed(!isSnapshot)
            #if EXTENSION_HOST
            extensions.setCapturePresentationAllowed(!isSnapshot)
            #endif
            capturePresentationChanged?(true)
            if liveMusicSession && prefs.showNowPlaying { nowPlaying.start() }
            updateAudioTap()
        }
    }
    @ObservationIgnored private var milestones = ChargingMilestones()
    @ObservationIgnored private var completionDelivered = false
    @ObservationIgnored private var deferredBatteryPeek: (PeekKind, Date)?

    /// The home page shows the music player instead of the clock.
    private(set) var showsPlayer = false
    /// The closed notch grows small "wings": album art left, bars right.
    private(set) var musicActive = false
    @ObservationIgnored private var visibleBars = 0
    @ObservationIgnored private var liveMusicSession = false

    // NotchWho holds its own phase/result deadline; battery alerts use the
    // monotonic record below and a token for stale timer cancellation.
    @ObservationIgnored private var peekUntil: Date?
    @ObservationIgnored private(set) var batteryPeekTiming: BatteryPeekTiming?
    @ObservationIgnored private var batteryPeekToken: UUID?
    @ObservationIgnored private var openWork: DispatchWorkItem?
    @ObservationIgnored private var collapseWork: DispatchWorkItem?
    @ObservationIgnored private var hoverDelays = HoverDelayPolicy()
    @ObservationIgnored private var peekWork: DispatchWorkItem?
    // Explicitly separate preview work from the real battery timer.
    @ObservationIgnored private var chargingPreviewGeneration: UUID?
    @ObservationIgnored private(set) var chargingPreviewTiming: BatteryPeekTiming?
    @ObservationIgnored private var chargingPreviewStartWork: DispatchWorkItem?
    @ObservationIgnored private var chargingPreviewEstimateWork: DispatchWorkItem?
    @ObservationIgnored private var chargingPreviewFinishWork: DispatchWorkItem?

    #if EXTENSION_HOST
    init(prefs: Preferences, shelf: ShelfStore? = nil, layouts: LayoutStore? = nil, extensions: ExtensionHost? = nil,
         camera: CameraController? = nil, audioLevels: (any AudioLevelSource)? = nil) {
        self.prefs = prefs
        self.camera = camera ?? CameraController()
        self.shelf = shelf ?? ShelfStore()
        self.layouts = layouts ?? LayoutStore()
        let extensions = extensions ?? .shared
        self.extensions = extensions
        self.audioLevels = audioLevels ?? extensions.liveAudio
        nowPlaying = NowPlayingController(source: Self.nowPlayingSource(extensions: extensions))
        #if NOTCHWHO_EXTENSION
        // The companion must not hold the camera while the mirror uses it.
        self.camera.onUseChange = { [weak self] _ in self?.updateCameraLease() }
        extensions.notchWho.onPhaseChange = { [weak self] phase in self?.notchWhoPhaseChanged(phase) }
        #endif
        extensions.onCapturePresentationChange = { [weak self] _ in self?.updateAudioTap() }
    }

    /// Where now playing comes from in builds that talk to companions. Direct
    /// follows every app through Browser Live Audio while it is connected. The
    /// App Store edition with companions keeps the App Store edition's own
    /// source (Apple Music and Spotify): Browser Live Audio only feeds the bars.
    static func nowPlayingSource(extensions: ExtensionHost) -> NowPlayingSource {
        #if DIRECT_DISTRIBUTION
        CompanionNowPlaying(companion: extensions.liveAudio)
        #else
        ScriptedNowPlaying()
        #endif
    }
    #else
    init(prefs: Preferences, shelf: ShelfStore? = nil, layouts: LayoutStore? = nil,
         camera: CameraController? = nil, audioLevels: (any AudioLevelSource)? = nil) {
        self.prefs = prefs
        self.camera = camera ?? CameraController()
        self.shelf = shelf ?? ShelfStore()
        self.layouts = layouts ?? LayoutStore()
        self.audioLevels = audioLevels ?? AudioLevelTap()
        nowPlaying = NowPlayingController()
    }
    #endif

    static let shelfHeight: CGFloat = 124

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

    var size: CGSize { panelConstraints.clamp(preferredSize) }

    private var preferredSize: CGSize {
        switch state {
        case .collapsed:
            if musicActive {
                return CGSize(width: notchSize.width + 2 * (notchSize.height + 6), height: notchSize.height)
            }
            return notchSize
        case .peek:
            #if NOTCHWHO_EXTENSION
            if case .notchWho = peekKind {
                // The top strip stays clear for the camera; the activity sits below it.
                let width = max(notchWhoPeekWidth, min(Self.maxWidth, notchSize.width + 120))
                return CGSize(width: width, height: notchSize.height + NotchWhoActivityView.contentHeight)
            }
            #endif
            if chargingBannerVisible, let layout = chargingLayout(for: presentationBattery) {
                // Fit the existing single row; no empty reserve for a longer
                // estimate. The physical hardware minimum and height stay intact.
                return CGSize(width: chargingShellWidth(layout),
                              height: notchSize.height + Self.chargingBannerHeight)
            }
            return CGSize(width: min(Self.maxWidth, notchSize.width + (batteryPeekRetained ? Self.chargingWingWidth : 160)),
                          height: notchSize.height)
        case .expanded:
            let width = max(notchSize.width + 300, prefs.expandedWidth)   // room for the top-strip controls
            switch page {
            case .home:
                // The notch grows to fit your widgets (up to what fits on screen).
                let fit = max(width, min(homeContentWidth, panelConstraints.maxBodyWidth))
                return CGSize(width: fit, height: notchSize.height + homeBodyHeight)
            case .mirror:
                return CGSize(width: width, height: notchSize.height + Preferences.mirrorHeight)
            case .settings:
                return CGSize(width: max(width, 540), height: notchSize.height + settingsBodyHeight)
            case .shelf:
                return CGSize(width: width, height: notchSize.height + Self.shelfHeight)
            }
        }
    }

    // MARK: Widgets

    static let widgetSpacing: CGFloat = 10
    static let editBarHeight: CGFloat = 30
    static let editBarGap: CGFloat = 10
    /// Widest the open notch gets (the window is 760 wide, minus the ears).
    static let maxWidth: CGFloat = 730

    /// Widgets on the home page right now. Now Playing hides when nothing
    /// plays, except while you're arranging.
    var homeWidgets: [WidgetConfig] {
        layouts.widgets.filter { $0.kind != .music || showsPlayer || isEditing }
    }

    private var widgetsWidth: CGFloat {
        let ws = homeWidgets.map(\.width)
        return ws.reduce(0, +) + CGFloat(max(ws.count - 1, 0)) * Self.widgetSpacing
    }

    private var mirrorSlotWidth: CGFloat {
        tinyMirrorLive ? Self.mirrorTileSize + Self.widgetSpacing : 0
    }

    /// Width the home page would like, edge gaps included.
    var homeContentWidth: CGFloat {
        max(widgetsWidth, homeWidgets.isEmpty ? 200 : 0) + mirrorSlotWidth + 2 * Self.edgeInset
    }

    var widgetViewportWidth: CGFloat { max(0, size.width - 2 * Self.edgeInset - mirrorSlotWidth) }

    /// Subtract the actual unscaled spacing first. Keep existing cards at
    /// a readable minimum; if they still don't fit, the board scrolls.
    var widgetScale: CGFloat {
        let widths = homeWidgets.map(\.width).reduce(0, +)
        let gaps = CGFloat(max(homeWidgets.count - 1, 0)) * Self.widgetSpacing
        return widths > 0 ? max(0.5, min(1, (widgetViewportWidth - gaps) / widths)) : 1
    }

    var widgetStripWidth: CGFloat {
        homeWidgets.map(\.width).reduce(0, +) * widgetScale
        + CGFloat(max(homeWidgets.count - 1, 0)) * Self.widgetSpacing
    }

    var widgetRowOverflows: Bool { widgetStripWidth > widgetViewportWidth + 0.5 }

    private var homeBodyHeight: CGFloat {
        var body = max(prefs.expandedHeight, 118)
        if homeWidgets.contains(where: { $0.size == .large }) { body = max(body, 150) }
        // Pressing the mirror makes the notch grow to fit the live tile.
        if tinyMirrorLive { body = max(body, Self.mirrorTileSize + 4 + Self.edgeInset) }
        if isEditing { body += Self.editBarHeight + Self.editBarGap }
        return min(body, panelConstraints.bodyHeight(notchHeight: notchSize.height))
    }

    /// Height of the widget row (the notch body minus the edge gaps).
    var widgetRowHeight: CGFloat {
        homeBodyHeight - 4 - Self.edgeInset - (isEditing ? Self.editBarHeight + Self.editBarGap : 0)
    }

    func canAddWidget(_ kind: WidgetKind) -> Bool {
        guard layouts.canAdd(kind) else { return false }
        let w = WidgetConfig(kind: kind).width
        return homeContentWidth + w + Self.widgetSpacing <= panelConstraints.maxBodyWidth
    }

    func canRestoreNote(size: WidgetSize) -> Bool {
        guard layouts.canAdd(.notes) else { return false }
        var widget = WidgetConfig(kind: .notes); widget.size = size
        return homeContentWidth + widget.width + Self.widgetSpacing <= Self.maxWidth
    }

    /// Changes the layout with the liquid spring, so the notch flows to its new size.
    func editLayout(_ change: (LayoutStore) -> Void) {
        morph(openAnimation) { change(layouts) }
    }

    func setEditing(_ on: Bool) {
        guard on != isEditing else { return }
        if on { cancelHoverClose() }
        if on && page != .home { show(.home) }
        morph(openAnimation) { isEditing = on }
        if !on {
            if !keyboardSessionActive { releaseKeyboard?() }
            if !isHovering && state == .expanded { scheduleCollapse(after: prefs.closeDelay) }
        }
    }

    func setTyping(_ on: Bool) {
        if on { cancelHoverClose() }
        isTyping = on
        if !on && !isHovering && !isEditing && state == .expanded { scheduleCollapse(after: prefs.closeDelay) }
    }

    /// Settings, arranging and typing keep the notch open when the mouse leaves.
    var isSticky: Bool { keyboardSessionActive || page == .settings || isEditing || isTyping }

    /// Explicit app/menu entry, not simulated pointer hover. Do not restore
    /// a prior camera page, mirror request, or private expanded snapshot.
    @discardableResult
    func openFromKeyboard(_ destination: NotchEntryDestination) -> Bool {
        guard captureAvailability.isAllowed else { return false }
        cancelHoverOpen()
        cancelHoverClose()
        closeMirrorCapture()
        cancelChargingPreview()
        keyboardSessionActive = true
        keyboardEntryGeneration &+= 1
        keyboardEntryDestination = destination
        morph(openAnimation) {
            state = .expanded
            page = destination.page
            tinyMirrorLive = false
            isEditing = false
            isTyping = false
        }
        withdrawEstimateReadWindow()
        return true
    }

    /// Escape/focus loss ends only an explicitly opened keyboard session.
    @discardableResult
    func endKeyboardSession() -> Bool {
        guard keyboardSessionActive else { return false }
        collapseNow()
        return true
    }

    /// You clicked somewhere else on screen.
    func clickedOutside() {
        guard state == .expanded, isSticky else { return }
        collapseNow()
    }

    /// Small outward "ears" at the top corners that blend into the menu bar.
    var topRadius: CGFloat { state == .expanded ? 14 : 6 }
    var bottomRadius: CGFloat { state == .expanded ? prefs.cornerRadius : 12 }

    /// Gap between the notch edge and boxes that sit in its bottom corners.
    nonisolated static let edgeInset: CGFloat = 14

    /// Corner radius for a box sitting `inset` points inside the notch's
    /// bottom corner, so both curves run parallel (Apple's concentric corners).
    func concentricRadius(inset: CGFloat = NotchModel.edgeInset) -> CGFloat {
        max(bottomRadius - inset, 8)
    }

    /// Deepest point of the shades' nose-bridge arch, reached mid-animation.
    /// At rest the arch is fully flattened, so the edges are straight.
    var bridgeDepth: CGFloat { 17 }
    var bridgeWidth: CGFloat { min(max(size.width * 0.2, 60), 120) }

    // MARK: Liquid

    /// Applies a change with a spring AND kicks off the liquid wobble.
    private func morph(_ animation: Animation, _ change: () -> Void) {
        let old = size
        let reduceMotion = displaySleeping || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : animation) { change() }
        guard !displaySleeping else { return }
        let new = size
        let dh = new.height - old.height
        let dw = new.width - old.width
        guard abs(dh) > 1 || abs(dw) > 1 else { return }
        liquidGrowing = dh > 0 || (abs(dh) <= 1 && dw > 0)
        liquidPulse += 1
    }

    /// How much wobble to apply (follows the Bounciness setting).
    var liquidAmount: Double { 0.5 + prefs.bounce * 2 }

    // MARK: Hover

    private var hoverFacts: HoverDelayPolicy.Facts {
        .init(allowed: captureAvailability.isAllowed, expanded: state == .expanded,
              hovering: isHovering, sticky: isSticky, draggingOut: draggingOut)
    }

    private func cancelHoverOpen() {
        hoverDelays.cancel(.open)
        openWork?.cancel(); openWork = nil
    }

    private func cancelHoverClose() {
        hoverDelays.cancel(.close)
        collapseWork?.cancel(); collapseWork = nil
    }

    func hoverBegan() {
        guard captureAvailability.isAllowed else { return }
        isHovering = true
        if chargingPreviewGeneration != nil {
            cancelChargingPreview()
            // The smaller actual notch may no longer contain the pointer.
            guard isHovering else { return }
        }
        Sounds.warmUp()
        cancelHoverClose()
        guard state != .expanded, openWork == nil else { return }
        let token = hoverDelays.request(.open)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let facts = self.hoverFacts
            guard let permitted = self.hoverDelays.consume(.open, token: token, facts: facts) else { return }
            self.openWork = nil
            if permitted { self.expand() }
        }
        openWork = work
        if prefs.openDelay <= 0 {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + prefs.openDelay, execute: work)
        }
    }

    func hoverEnded() {
        isHovering = false
        cancelHoverOpen()
        guard captureAvailability.isAllowed else { return }
        if draggingOut { return }       // closes after you drop it somewhere
        // Settings, arranging and typing stay open until you click elsewhere.
        guard state == .expanded, !isSticky, collapseWork == nil else { return }
        scheduleCollapse(after: prefs.closeDelay)
    }

    /// A little "I'm here" tap when Notchako starts (after a restart or when
    /// you open it): a soft tick, then a firmer one. Mac haptics only play
    /// through a Force Touch trackpad while a finger is resting on it.
    func launchHaptic() {
        guard capturePresentationAllowed, prefs.hapticsEnabled else { return }
        let haptics = NSHapticFeedbackManager.defaultPerformer
        haptics.perform(.alignment, performanceTime: .now)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            guard self?.capturePresentationAllowed == true else { return }
            haptics.perform(.levelChange, performanceTime: .now)
        }
    }

    private func expand() {
        guard captureAvailability.isAllowed else { return }
        cancelChargingPreview()
        Sounds.play(.hover)
        if prefs.hapticsEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        morph(openAnimation) { state = .expanded }
        withdrawEstimateReadWindow()
    }

    private func collapseNow() {
        cancelHoverOpen()
        cancelHoverClose()
        closeMirrorCapture()
        morph(closeAnimation) {
            state = isPeeking ? .peek : .collapsed
            page = .home
            tinyMirrorLive = false      // camera is never left on after closing
            isEditing = false
            isTyping = false
            keyboardSessionActive = false
            keyboardEntryDestination = nil
        }
        releaseKeyboard?()
        #if NOTCHWHO_EXTENSION
        updateCameraLease()
        #endif
    }

    private func scheduleCollapse(after delay: Double) {
        guard hoverFacts.allows(.close) else { return }
        cancelHoverClose()
        let token = hoverDelays.request(.close)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let facts = self.hoverFacts
            guard let permitted = self.hoverDelays.consume(.close, token: token, facts: facts) else { return }
            self.collapseWork = nil
            if permitted { self.collapseNow() }
        }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Size of the live mirror tile on the home page.
    static let mirrorTileSize: CGFloat = 150

    /// An explicit click creates a request; merely mounting a SwiftUI view
    /// does not. The actual preview can consume only this one matching token.
    var canOpenMirror: Bool {
        if isSnapshot { return true }
        guard capturePresentationAllowed, prefs.showCameraButton, !camera.hasCaptureLease else { return false }
        #if NOTCHWHO_EXTENSION
        return extensions.notchWho.canHostAcquireCamera
        #else
        return true
        #endif
    }

    private func requestMirrorCapture() -> Bool {
        guard !isSnapshot, canOpenMirror else { return false }
        let request = UUID()
        mirrorRequest = request
        pendingMirrorStart = request
        return true
    }

    private func closeMirrorCapture() {
        let hadRequest = mirrorRequest != nil || camera.hasCaptureLease
        pendingMirrorStart = nil
        mirrorRequest = nil
        if hadRequest { camera.stop() }
        #if NOTCHWHO_EXTENSION
        updateCameraLease()
        #endif
    }

    func mirrorPresentationAppeared(request: UUID?, tiny: Bool) {
        guard capturePresentationAllowed, let request, request == mirrorRequest,
              request == pendingMirrorStart, state == .expanded, prefs.showCameraButton,
              (tiny ? (page == .home && tinyMirrorLive && prefs.mirrorStyle == .tiny)
                    : (page == .mirror && prefs.mirrorStyle == .full)) else { return }
        #if NOTCHWHO_EXTENSION
        guard extensions.notchWho.hostReservationCanStart else {
            mirrorPresentationDisappeared(request: request)
            return
        }
        #endif
        pendingMirrorStart = nil
        camera.start()
    }

    func mirrorPresentationDisappeared(request: UUID?) {
        guard let request, request == mirrorRequest else { return }
        closeMirrorCapture()
        tinyMirrorLive = false
        if page == .mirror { page = .home }
    }

    /// If settings remove the camera button or switch styles, close the
    /// existing preview instead of remounting it as a new acquisition.
    func mirrorPreferencesChanged() {
        guard !prefs.showCameraButton || (tinyMirrorLive && prefs.mirrorStyle != .tiny)
                || (page == .mirror && prefs.mirrorStyle != .full) else { return }
        closeMirrorCapture()
        tinyMirrorLive = false
        if page == .mirror { page = .home }
    }

    /// Opens or closes the tiny mirror; the notch grows or shrinks to fit it.
    func setMirrorOpen(_ open: Bool) {
        guard open != tinyMirrorLive else { return }
        if open {
            guard isSnapshot || requestMirrorCapture() else { return }
        } else {
            closeMirrorCapture()
        }
        morph(open ? openAnimation : closeAnimation) { tinyMirrorLive = open }
        #if NOTCHWHO_EXTENSION
        updateCameraLease()
        #endif
    }

    func show(_ page: ExpandedPage) {
        guard captureAvailability.isAllowed else { return }
        // Ordinary page navigation is not a new keyboard-entry focus request.
        keyboardEntryDestination = nil
        if page == .settings { cancelHoverClose() }
        if page == .mirror && self.page != .mirror {
            if tinyMirrorLive {
                closeMirrorCapture()
                tinyMirrorLive = false
            }
            guard isSnapshot || requestMirrorCapture() else { return }
        } else if (self.page == .mirror && page != .mirror) || (tinyMirrorLive && page != .home) {
            closeMirrorCapture()
        }
        cancelChargingPreview()
        morph(openAnimation) {
            self.page = page
            if page != .home {
                tinyMirrorLive = false     // camera off when you leave home
                isEditing = false
            }
        }
        #if NOTCHWHO_EXTENSION
        updateCameraLease()
        #endif
    }

    // MARK: Shelf

    /// A file drag reached the notch: open straight into the shelf.
    func fileDragEntered() {
        guard captureAvailability.isAllowed else { return }
        hoverBegan()
        guard isHovering else { return }
        cancelHoverOpen()
        if state != .expanded { expand() }
        if page != .shelf { show(.shelf) }
    }

    /// Something was dropped anywhere on the open notch.
    func dropped(_ providers: [NSItemProvider]) -> Bool {
        guard captureAvailability.isAllowed else { return false }
        let ok = shelf.handleDrop(providers)
        if ok && page != .shelf { show(.shelf) }
        return ok
    }

    func dragOutBegan() {
        cancelHoverClose()
        draggingOut = true
    }

    /// Mouse button released anywhere (from the panel's event monitor).
    func mouseUp() {
        guard draggingOut else { return }
        draggingOut = false
        // The file may have been moved out of its folder by the drop.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.shelf.prune() }
        if !isHovering && state == .expanded { scheduleCollapse(after: prefs.closeDelay) }
    }

    // MARK: Settings

    func openSettings() { show(.settings) }

    func closeSettings() {
        guard page == .settings else { return }
        if isHovering || keyboardSessionActive { show(.home) } else { collapseNow() }
    }

    func selectTab(_ tab: SettingsTab) {
        guard tab != settingsTab else { return }
        morph(.spring(response: prefs.animationResponse, dampingFraction: 0.8)) { settingsTab = tab }
    }

    /// "Try it" buttons: pour the notch back in, then show the alert.
    func tryPeek(_ kind: PeekKind) {
        collapseNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.showPeek(kind)
        }
    }

    // MARK: Notifications (live activities)

    private var isPeeking: Bool {
        (peekUntil ?? .distantPast) > Date()
            || (batteryPeekTiming.map { DispatchTime.now() < $0.deadline } ?? false)
            || (chargingPreviewTiming.map { DispatchTime.now() < $0.deadline } ?? false)
            || (batteryPeekRetained && canRetainBattery)
    }

    /// Resize an already visible banner with the same short transaction as
    /// the ETA row. Starting/replacing/folding alerts keep their own animation.
    /// The caller reconciles the pointer after its timer/notification work to
    /// avoid resurrecting a replaced preview through a synchronous callback.
    @discardableResult
    private func updatePresentedBattery(_ info: BatteryInfo, simulated: Bool) -> Bool {
        let currentlyPresenting = state == .peek && batteryOwnsPeek && !batteryPeekRetained
            && isChargingPreviewActive == simulated && info.availability == .available
        let target: CGSize? = currentlyPresenting ? {
            if let layout = chargingLayout(for: info) {
                return CGSize(width: chargingShellWidth(layout), height: notchSize.height + Self.chargingBannerHeight)
            }
            // If an ETA-only row loses its estimate eligibility (e.g. pause),
            // it still returns to the selected side-wing presentation.
            return CGSize(width: min(Self.maxWidth, notchSize.width + 160), height: notchSize.height)
        }() : nil
        let changesWidth = target.map { $0 != size } ?? false
        let assign = {
            if simulated { self.chargingPreviewBattery = info }
            else { self.battery = info }
        }
        if changesWidth {
            let reduceMotion = isSnapshot || displaySleeping || info.lowPowerMode
                || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduceMotion ? nil : .easeInOut(duration: ChargingPresentation.estimateTransitionDuration)) {
                assign()
            }
        } else {
            assign()
        }
        return changesWidth
    }

    func updateBattery(_ info: BatteryInfo, plugChanged: Bool) {
        let previous = battery
        guard previous != info else { return }
        let resizedPresentation = updatePresentedBattery(info, simulated: false)
        defer { if resizedPresentation { chargingGeometryChanged?() } }
        if info.availability != .available || plugChanged {
            cancelChargingPreview()
        }
        let milestone = milestones.update(previous: previous, current: info)
        if info.availability == .available && !info.isPluggedIn { completionDelivered = false }
        if info.availability != .available {
            deferredBatteryPeek = nil
            dismissBatteryPeek()
            return
        }
        // A reported 100% is enough to stop the charging activity, even if
        // macOS is still finishing charge and has not confirmed .fullyCharged.
        if chargingReachedReportedLimit || info.state == .fullyCharged {
            if deferredBatteryPeek?.0 == .charging { deferredBatteryPeek = nil }
            if chargingPreviewGeneration == nil && peekKind == .charging
                && (batteryPeekTiming != nil || batteryPeekRetained) {
                dismissBatteryPeek()
            }
        }
        guard let previous, previous.availability == .available, info.availability == .available else {
            if info.state == .fullyCharged { completionDelivered = true }
            if canRetainBattery && chargingPreviewGeneration == nil { presentRetainedBattery() }
            return
        }
        if !info.isPluggedIn && previous.isPluggedIn {
            deferredBatteryPeek = nil
            dismissBatteryPeek()
        }
        let completed = info.state == .fullyCharged && previous.state != .fullyCharged && !completionDelivered
        if info.state == .fullyCharged { completionDelivered = true }
        if info.isPluggedIn && !previous.isPluggedIn {
            if deferredBatteryPeek?.0 == .lowBattery { deferredBatteryPeek = nil }
            if peekKind == .lowBattery && batteryPeekTiming != nil { dismissBatteryPeek() }
        }
        if previous.state == .fullyCharged && info.state != .fullyCharged {
            if deferredBatteryPeek?.0 == .fullyCharged { deferredBatteryPeek = nil }
            if peekKind == .fullyCharged && batteryPeekTiming != nil { dismissBatteryPeek() }
        }
        if batteryPeekRetained && !canRetainBattery {
            dismissBatteryPeek()
        }
        let threshold = prefs.lowBatteryThreshold
        if completed && prefs.fullChargeAlert {
            showPeek(.fullyCharged)
        } else if prefs.lowBatteryAlert, !info.isPluggedIn,
                  info.percent <= threshold, previous.percent > threshold {
            showPeek(.lowBattery)
        } else if plugChanged && info.isPluggedIn && prefs.chargingAlert {
            showPeek(.charging)
        } else if milestone != nil && prefs.dynamicCharging && prefs.chargingMilestones {
            showPeek(.charging)
        } else {
            // Real readings still update facts and dedupe above, but routine
            // percentage/ETA changes cannot drive or extend a simulated alert.
            guard chargingPreviewGeneration == nil else { return }
            // Estimate-only readings do not generate another alert; at most
            // they earn the first-entry read window on the currently timed one.
            if info.state != .charging || !prefs.dynamicCharging || !prefs.showTimeToFull {
                withdrawEstimateReadWindow()
            } else if previous.timeToFull == nil, info.timeToFull != nil {
                resolveEstimateReadWindow()
            }
            if canRetainBattery && !isPeeking { presentRetainedBattery() }
        }
    }

    private func resolveEstimateReadWindow() {
        guard batteryOwnsPeek, var timing = batteryPeekTiming else { return }
        let oldDeadline = timing.deadline
        timing.estimateResolved(at: .now(),
                                eligible: chargingBannerVisible && !displaySleeping && peekKind == .charging
                                    && battery?.state == .charging && prefs.showTimeToFull && allowsBatteryPeek(.charging))
        if timing.deadline != oldDeadline {
            scheduleBatteryPeek(timing)
        } else {
            batteryPeekTiming = timing
        }
    }

    private func withdrawEstimateReadWindow() {
        guard batteryOwnsPeek, var timing = batteryPeekTiming else { return }
        let oldDeadline = timing.deadline
        timing.withdrawEstimateWindow()
        if timing.deadline != oldDeadline {
            if timing.deadline <= .now() {
                finishBatteryPresentation()
            } else {
                scheduleBatteryPeek(timing)
            }
        } else {
            batteryPeekTiming = timing
        }
    }

    private func cancelBatteryPeekTimer() {
        peekWork?.cancel()
        peekWork = nil
        batteryPeekTiming = nil
        batteryPeekToken = nil
    }

    /// Install the replacement before presenting the shape; a reentrant
    /// geometry callback or newer alert may then safely cancel this token.
    private func scheduleBatteryPeek(_ timing: BatteryPeekTiming) {
        peekWork?.cancel()
        batteryPeekTiming = timing
        let token = UUID()
        batteryPeekToken = token
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.batteryPeekToken == token,
                  self.batteryPeekTiming?.deadline == timing.deadline else { return }
            self.finishBatteryPresentation()
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: timing.deadline, execute: work)
    }

    private var batteryOwnsPeek: Bool {
        #if NOTCHWHO_EXTENSION
        if case .notchWho = peekKind { return false }
        #endif
        return true
    }

    /// Retention is a presentation intent, not an infinite alert deadline.
    /// Never change the user's expanded utility or interrupt NotchWho.
    private func presentRetainedBattery() {
        guard canRetainBattery else { return }
        #if NOTCHWHO_EXTENSION
        if case .notchWho = peekKind, isPeeking { return }
        #endif
        cancelBatteryPeekTimer()
        peekUntil = nil
        animateCharging {
            peekKind = .charging
            batteryPeekRetained = true
            if state == .collapsed { state = .peek }
        }
    }

    private func animateCharging(_ change: () -> Void) {
        // Skip the longer liquid rebound for the small notification; retain
        // the app's original spring for utility hover and unrelated activity.
        let old = size
        let reduceMotion = isSnapshot || displaySleeping || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : Self.chargingTransition) { change() }
        if size != old { chargingGeometryChanged?() }
    }

    private func dismissBatteryPeek() {
        guard batteryOwnsPeek else { return }
        cancelBatteryPeekTimer()
        peekUntil = nil
        animateCharging {
            batteryPeekRetained = false
            if state == .peek { state = .collapsed }
        }
    }

    func finishBatteryPresentation() {
        guard batteryOwnsPeek else { return }
        if canRetainBattery {
            presentRetainedBattery()
        } else {
            dismissBatteryPeek()
        }
    }

    func chargingPreferencesChanged() {
        guard batteryOwnsPeek else { return }
        if chargingPreviewGeneration != nil {
            if !prefs.dynamicCharging || !prefs.showTimeToFull { withdrawChargingPreviewEstimate() }
            return
        }
        if !prefs.dynamicCharging || !prefs.showTimeToFull {
            withdrawEstimateReadWindow()
        }
        if batteryPeekRetained && !canRetainBattery {
            dismissBatteryPeek()
        } else if canRetainBattery && !isPeeking {
            presentRetainedBattery()
        }
        // Preference changes cannot earn an extension. Removing ETA support
        // withdraws any extra window without disturbing the original alert.
    }

    // MARK: Explicit charging animation preview

    private var canStartChargingPreview: Bool {
        guard !displaySleeping, !musicActive, batteryPeekTiming == nil,
              !draggingOut, state != .expanded || page == .settings else { return false }
        #if NOTCHWHO_EXTENSION
        // A phase can be active but hidden while Settings is open.
        guard !notchWhoIsShowing, extensions.notchWho.phase == .idle else { return false }
        #endif
        return true
    }

    /// Owner-triggered from Settings → Alerts. No simulated values ever enter
    /// the monitor, actual battery, milestones, notification records or prefs.
    @discardableResult
    func previewChargingAnimation() -> Bool {
        guard canStartChargingPreview else { return false }
        cancelChargingPreview()
        let wasExpanded = state == .expanded
        cancelHoverOpen()
        cancelHoverClose()
        if wasExpanded {
            collapseNow()
            chargingGeometryChanged?()
        }
        guard canStartChargingPreview else { return false }
        let generation = UUID()
        chargingPreviewGeneration = generation
        if wasExpanded {
            // Give the settings contraction time to clear the pointer before
            // presenting the real, centered notch row.
            let work = DispatchWorkItem { [weak self] in self?.startChargingPreview(generation) }
            chargingPreviewStartWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        } else {
            startChargingPreview(generation)
        }
        return true
    }

    private var configuredBatteryPeekSeconds: TimeInterval {
        prefs.peekDuration.isFinite ? min(10, max(0.1, prefs.peekDuration)) : Preferences.Defaults.peekDuration
    }

    private func makeBatteryPeekTiming(kind: PeekKind, info: BatteryInfo?, start: DispatchTime,
                                       duration: TimeInterval) -> BatteryPeekTiming {
        BatteryPeekTiming(start: start, duration: duration,
                          waitingForFirstEstimate: kind == .charging && state != .expanded
                              && info?.state == .charging && info?.timeToFull == nil
                              && prefs.dynamicCharging && prefs.showTimeToFull)
    }

    private func startChargingPreview(_ generation: UUID) {
        guard chargingPreviewGeneration == generation else { return }
        chargingPreviewStartWork = nil
        guard canStartChargingPreview, state != .expanded else {
            cancelChargingPreview()
            return
        }
        let fixture = BatteryInfo(percent: 77, isCharging: true, isPluggedIn: true)
        let start = DispatchTime.now()
        let duration = configuredBatteryPeekSeconds
        let timing = makeBatteryPeekTiming(kind: .charging, info: fixture, start: start, duration: duration)
        scheduleChargingPreviewFinish(timing, generation: generation)
        if timing.waitingForFirstEstimate {
            // Same grace policy as the actual alert, with one explicit late
            // fixture resolution; no power I/O or polling.
            let work = DispatchWorkItem { [weak self] in self?.resolveChargingPreviewEstimate(generation) }
            chargingPreviewEstimateWork = work
            DispatchQueue.main.asyncAfter(deadline: start + duration * 0.8, execute: work)
        }
        animateCharging {
            chargingPreviewBattery = fixture
            peekKind = .charging
            batteryPeekRetained = false
            state = .peek
        }
    }

    private func scheduleChargingPreviewFinish(_ timing: BatteryPeekTiming, generation: UUID) {
        chargingPreviewFinishWork?.cancel()
        chargingPreviewTiming = timing
        let deadline = timing.deadline
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.chargingPreviewGeneration == generation,
                  self.chargingPreviewTiming?.deadline == deadline else { return }
            self.cancelChargingPreview()
        }
        chargingPreviewFinishWork = work
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: work)
    }

    private func resolveChargingPreviewEstimate(_ generation: UUID) {
        guard chargingPreviewGeneration == generation else { return }
        chargingPreviewEstimateWork = nil
        guard var fixture = chargingPreviewBattery, var timing = chargingPreviewTiming,
              DispatchTime.now() < timing.deadline, state == .peek, !displaySleeping else {
            cancelChargingPreview()
            return
        }
        guard prefs.dynamicCharging && prefs.showTimeToFull else { return }
        fixture.minutesToFull = 77
        let resizedPresentation = updatePresentedBattery(fixture, simulated: true)
        let oldDeadline = timing.deadline
        timing.estimateResolved(at: .now(), eligible: chargingBannerVisible && peekKind == .charging)
        if timing.deadline != oldDeadline {
            scheduleChargingPreviewFinish(timing, generation: generation)
        } else {
            chargingPreviewTiming = timing
        }
        if resizedPresentation { chargingGeometryChanged?() }
    }

    private func withdrawChargingPreviewEstimate() {
        chargingPreviewEstimateWork?.cancel()
        chargingPreviewEstimateWork = nil
        guard let generation = chargingPreviewGeneration, var timing = chargingPreviewTiming else { return }
        let oldDeadline = timing.deadline
        timing.withdrawEstimateWindow()
        if timing.deadline != oldDeadline {
            if timing.deadline <= .now() { cancelChargingPreview() }
            else { scheduleChargingPreviewFinish(timing, generation: generation) }
        } else {
            chargingPreviewTiming = timing
        }
    }

    private func cancelChargingPreview(restoreActual: Bool = true) {
        guard chargingPreviewGeneration != nil || chargingPreviewBattery != nil else { return }
        chargingPreviewGeneration = nil
        chargingPreviewTiming = nil
        chargingPreviewStartWork?.cancel()
        chargingPreviewEstimateWork?.cancel()
        chargingPreviewFinishWork?.cancel()
        chargingPreviewStartWork = nil
        chargingPreviewEstimateWork = nil
        chargingPreviewFinishWork = nil
        if restoreActual && batteryOwnsPeek && batteryPeekTiming == nil {
            // Return to the current real battery's normal retention (or idle
            // music), not whatever was true when the preview started.
            animateCharging {
                chargingPreviewBattery = nil
                batteryPeekRetained = canRetainBattery
                if state != .expanded {
                    peekKind = .charging
                    state = canRetainBattery ? .peek : .collapsed
                }
            }
        } else {
            chargingPreviewBattery = nil
        }
    }

    // MARK: Music

    func startMusic() {
        liveMusicSession = true
        nowPlaying.onChange = { [weak self] in self?.musicChanged() }
        if capturePresentationAllowed && prefs.showNowPlaying { nowPlaying.start() }
    }

    /// Dev tools: fake music for snapshots.
    func startMusicPreview(_ info: NowPlayingInfo?, artwork: NSImage?) {
        nowPlaying.onChange = { [weak self] in self?.musicChanged() }
        nowPlaying.preview(info, artwork: artwork)
    }

    /// Settings → Music → "Show now playing".
    func setNowPlayingEnabled(_ on: Bool) {
        if prefs.showNowPlaying != on { prefs.showNowPlaying = on }
        if on && liveMusicSession && capturePresentationAllowed { nowPlaying.start() }
        else { nowPlaying.stop() }
        musicChanged()
    }

    /// Re-checks what the notch should show after music or settings change.
    func musicChanged() {
        let info = prefs.showNowPlaying ? nowPlaying.info : nil
        let player = info != nil
        let activity = prefs.showMusicActivity && (info?.playing ?? false)
        if player != showsPlayer || activity != musicActive {
            let started = activity && !musicActive
            let stopped = !activity && musicActive
            let oldSize = size
            morph(peekAnimation) {
                showsPlayer = player
                musicActive = activity
                if started {
                    // One transition, not a collapse followed by a second
                    // expansion: hand normal idle ownership to the waves.
                    cancelChargingPreview(restoreActual: false)
                    if deferredBatteryPeek?.0 != .lowBattery { deferredBatteryPeek = nil }
                    let keepLowWarning = peekKind == .lowBattery
                        && (batteryPeekTiming.map { DispatchTime.now() < $0.deadline } ?? false)
                        && allowsBatteryPeek(.lowBattery)
                    if batteryOwnsPeek && !keepLowWarning {
                        cancelBatteryPeekTimer()
                        peekUntil = nil
                        batteryPeekRetained = false
                        if state == .peek { state = .collapsed }
                    }
                } else if stopped && batteryOwnsPeek && canRetainBattery && !isPeeking {
                    // Re-read current actual state; never replay an alert
                    // suppressed or canceled while music was active.
                    peekKind = .charging
                    batteryPeekRetained = true
                    if state == .collapsed { state = .peek }
                }
            }
            // An automatic ownership handoff can shrink the old hover area.
            if (started || stopped) && size != oldSize { chargingGeometryChanged?() }
        }
        updateAudioTap()
    }

    /// Bar heights for right now: real audio when possible, else a gentle animation.
    func visualizerLevels(at date: Date) -> [Float] {
        guard captureAvailability.isAllowed else { return [Float](repeating: 0, count: AudioBands.count) }
        if !isSnapshot && prefs.visualizerMode == .live {
            let snap = audioLevels.snapshot()
            if snap.live { return snap.levels }
        }
        return SyntheticLevels.levels(at: date)
    }

    func visualizerAppeared() { visibleBars += 1; updateAudioTap() }
    func visualizerDisappeared() { visibleBars = max(visibleBars - 1, 0); updateAudioTap() }

    /// Live levels are only asked for while bars are on screen and music plays.
    private func updateAudioTap() {
        let playing = prefs.showNowPlaying && (nowPlaying.info?.playing ?? false)
        #if EXTENSION_HOST
        let extensionAllowed = extensions.capturePresentationAllowed
        #else
        let extensionAllowed = true
        #endif
        audioLevels.setActive(capturePresentationAllowed && extensionAllowed && visibleBars > 0 && playing && prefs.visualizerMode == .live)
    }

    func showPeek(_ kind: PeekKind) {
        // Real events have already been consumed by the battery monitor.
        // Ineligible alerts are discarded, including before NotchWho deferral.
        guard allowsBatteryPeek(kind) else { return }
        #if NOTCHWHO_EXTENSION
        // A live NotchWho session owns the peek; battery alerts wait their turn.
        if case .notchWho = peekKind, isPeeking {
            if case .notchWho = kind {} else {
                deferredBatteryPeek = (kind, Date())
                return
            }
        }
        #endif
        cancelChargingPreview(restoreActual: false)
        let timing = makeBatteryPeekTiming(kind: kind, info: battery, start: .now(), duration: configuredBatteryPeekSeconds)
        peekUntil = nil
        scheduleBatteryPeek(timing)
        animateCharging {
            peekKind = kind
            batteryPeekRetained = false
            if state == .collapsed { state = .peek }
        }
    }

}

#if NOTCHWHO_EXTENSION
// MARK: - NotchWho activity

extension NotchModel {
    /// The mirror is open, opening, or about to open: the camera is Notchako's.
    var mirrorUsesCamera: Bool {
        mirrorRequest != nil || camera.hasCaptureLease
    }

    /// Tells NotchWho when the mirror takes the camera and when it gives it back.
    func updateCameraLease() {
        extensions.notchWho.hostCameraChanged(inUse: mirrorUsesCamera)
    }

    /// How long a result (welcome, unrecognized, timeout…) stays before contracting.
    static let notchWhoResultHold: TimeInterval = 1.6
    /// Contraction back to the previous (collapsed) state.
    static let notchWhoContract = Animation.smooth(duration: 0.25)

    var notchWhoIsShowing: Bool {
        if case .notchWho = peekKind { return state == .peek || isPeeking }
        return false
    }

    /// Width for one phase: room either side of the notch, capped to what fits.
    func notchWhoWidth(for phase: NotchWhoPhase) -> CGFloat {
        min(Self.maxWidth, max(notchSize.width + 120, NotchWhoActivityView.contentWidth(for: phase)))
    }

    /// Event-driven: called by the NotchWho client on every phase change (no polling).
    func notchWhoPhaseChanged(_ phase: NotchWhoPhase) {
        guard captureAvailability.isAllowed else { return }
        guard phase != .idle else {
            // A result still on screen finishes its hold; a cancelled session contracts now.
            if notchWhoHold == nil { endNotchWhoPeek() }
            return
        }
        notchWhoHold?.cancel()
        notchWhoHold = nil
        // The notch Settings page is open: the pane shows status instead.
        guard page != .settings else { return }
        cancelChargingPreview(restoreActual: false)
        let width = notchWhoIsShowing ? max(notchWhoPeekWidth, notchWhoWidth(for: phase)) : notchWhoWidth(for: phase)
        cancelBatteryPeekTimer()
        // Active phases hold the peek (also across hover/expand); results time out.
        peekUntil = phase.isActive ? .distantFuture : Date().addingTimeInterval(Self.notchWhoResultHold)
        morph(peekAnimation) {
            peekKind = .notchWho(phase)
            batteryPeekRetained = false
            notchWhoPeekWidth = width
            if state == .collapsed { state = .peek }
        }
        guard !phase.isActive else { return }
        let work = DispatchWorkItem { [weak self] in self?.endNotchWhoPeek() }
        notchWhoHold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.notchWhoResultHold, execute: work)
    }

    private func deferredBatteryStillApplies(_ kind: PeekKind) -> Bool {
        guard let battery, battery.availability == .available, allowsBatteryPeek(kind) else { return false }
        switch kind {
        case .charging: return battery.isPluggedIn && (prefs.chargingAlert || prefs.chargingMilestones)
        case .fullyCharged: return battery.state == .fullyCharged && prefs.fullChargeAlert
        case .lowBattery:
            return !battery.isPluggedIn && prefs.lowBatteryAlert
                && (battery.reportedPercent ?? 100) <= prefs.lowBatteryThreshold
        case .notchWho: return false
        }
    }

    /// Contracts a NotchWho peek back to the collapsed notch. Battery peeks are untouched.
    func endNotchWhoPeek() {
        notchWhoHold?.cancel()
        notchWhoHold = nil
        guard case .notchWho = peekKind else { return }
        peekUntil = nil
        let pending = deferredBatteryPeek
        deferredBatteryPeek = nil
        if let (kind, date) = pending,
           Date().timeIntervalSince(date) < 15, deferredBatteryStillApplies(kind) {
            showPeek(kind)
        } else if canRetainBattery {
            presentRetainedBattery()
        } else {
            morph(Self.notchWhoContract) {
                peekKind = .charging
                if state == .peek { state = .collapsed }
            }
        }
    }

}
#endif
