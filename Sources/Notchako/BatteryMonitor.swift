import AppKit
import IOKit.ps

/// Missing readings and battery-less Macs are distinct; neither invents a percentage.
struct BatteryInfo: Equatable {
    enum Availability: Equatable { case available, unavailable, noBattery }
    enum State: Equatable { case discharging, charging, pluggedIn, fullyCharged, unavailable, noBattery }
    var percent: Int
    var isCharging: Bool
    var isPluggedIn: Bool
    var isCharged = false
    var minutesToFull: Int? = nil
    var lowPowerMode = false
    var availability: Availability = .available

    var state: State {
        switch availability {
        case .unavailable: return .unavailable
        case .noBattery: return .noBattery
        case .available: break
        }
        guard isPluggedIn else { return .discharging }
        if isCharged { return .fullyCharged }
        return isCharging ? .charging : .pluggedIn
    }
    var fraction: Double { Double(min(100, max(0, percent))) / 100 }
    var reportedPercent: Int? { availability == .available ? min(100, max(0, percent)) : nil }
    var timeToFull: String? {
        guard state == .charging, let minutesToFull, minutesToFull > 0 else { return nil }
        return minutesToFull < 60 ? "\(minutesToFull) min until full" : "\(minutesToFull / 60)h \(minutesToFull % 60)m until full"
    }
    /// Display an honest pending state while macOS calculates a fresh estimate.
    /// Never preserve a previous estimate after a nil reading or a state change.
    func chargingEstimateText(enabled: Bool) -> String? {
        guard enabled, state == .charging else { return nil }
        return timeToFull ?? "Calculating…"
    }
    func status(playful: Bool) -> String {
        switch state {
        case .unavailable: return "Battery unavailable"
        case .noBattery: return "No internal battery"
        case .fullyCharged: return playful ? "Fully juiced." : "Fully charged"
        case .pluggedIn: return playful ? "Taking a break." : "Plugged in"
        case .discharging:
            if playful && percent <= 10 { return "Barely alive." }
            if playful && percent <= 20 { return "Feed me, please." }
            return "On battery"
        case .charging:
            guard playful else { return "Charging" }
            switch percent {
            case ..<40: return "Refueling…"
            case ..<70: return "We're getting there."
            case ..<90: return "Feeling energized."
            default: return "Almost unstoppable."
            }
        }
    }

    static func decode(_ descriptions: [[String: Any]]?, lowPowerMode: Bool) -> BatteryInfo {
        func missing(_ availability: Availability) -> BatteryInfo {
            BatteryInfo(percent: 0, isCharging: false, isPluggedIn: false,
                        lowPowerMode: lowPowerMode, availability: availability)
        }
        guard let descriptions else { return missing(.unavailable) }
        guard let d = descriptions.first(where: {
            $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType && $0[kIOPSIsPresentKey] as? Bool != false
        }) else { return missing(.noBattery) }
        guard let cap = d[kIOPSCurrentCapacityKey] as? Int,
              let maximum = d[kIOPSMaxCapacityKey] as? Int, cap >= 0, maximum > 0,
              let power = d[kIOPSPowerSourceStateKey] as? String,
              [kIOPSACPowerValue, kIOPSBatteryPowerValue].contains(power),
              let charging = d[kIOPSIsChargingKey] as? Bool
        else { return missing(.unavailable) }
        let plugged = power == kIOPSACPowerValue
        let minutes = d[kIOPSTimeToFullChargeKey] as? Int
        return BatteryInfo(percent: min(100, Int((Double(cap) / Double(maximum) * 100).rounded())),
                           isCharging: plugged && charging, isPluggedIn: plugged,
                           isCharged: plugged && !charging && d[kIOPSIsChargedKey] as? Bool == true,
                           minutesToFull: minutes.flatMap { $0 > 0 ? $0 : nil }, lowPowerMode: lowPowerMode)
    }
}

/// One main-run-loop source. No battery polling or work while idle.
@MainActor
final class BatteryMonitor {
    var onChange: ((BatteryInfo, _ plugChanged: Bool) -> Void)?
    var onDisplaySleep: ((Bool) -> Void)?
    private var source: CFRunLoopSource?
    private var last: BatteryInfo?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            MainActor.assumeIsolated {
                Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue().refresh()
            }
        }, ctx)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.didWakeNotification) { $0.onDisplaySleep?(false); $0.refresh() }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.onDisplaySleep?(true) }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.onDisplaySleep?(true) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.onDisplaySleep?(false); $0.refresh() }
        observe(.default, .NSProcessInfoPowerStateDidChange) { $0.refresh() }
        refresh()
    }
    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         action: @escaping (BatteryMonitor) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        observers.append((center, token))
    }
    func stop() {
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        started = false
        last = nil
    }
    deinit {
        if let source { CFRunLoopSourceInvalidate(source) }
        for (center, token) in observers { center.removeObserver(token) }
    }
    func refresh() { accept(Self.read()) }
    /// Shared deduplication path, also exercised with fixtures in tests.
    func accept(_ info: BatteryInfo) {
        guard info != last else { return }
        let plugChanged = last?.availability == .available && info.availability == .available
            && last?.isPluggedIn != info.isPluggedIn
        last = info
        onChange?(info, plugChanged)
    }
    static func read() -> BatteryInfo {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return .decode(nil, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled) }
        let descriptions = list.compactMap {
            IOPSGetPowerSourceDescription(blob, $0)?.takeUnretainedValue() as? [String: Any]
        }
        return .decode(descriptions.count == list.count ? descriptions : nil, lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }
}

/// Milestones are consumed once per physical connection, even when disabled.
struct ChargingMilestones {
    private(set) var delivered: Set<Int> = []
    private var connected = false
    mutating func update(previous: BatteryInfo?, current: BatteryInfo) -> Int? {
        guard current.availability == .available else { return nil }
        guard current.isPluggedIn else { connected = false; delivered.removeAll(); return nil }
        if !connected {
            connected = true
            delivered = Set([25, 50, 75, 80, 90, 100].filter { $0 <= current.percent })
            return nil
        }
        guard let previous, previous.availability == .available, (current.state == .charging || current.state == .fullyCharged) else { return nil }
        let crossed = [25, 50, 75, 80, 90, 100].filter {
            previous.percent < $0 && current.percent >= $0 && !delivered.contains($0)
        }
        delivered.formUnion(crossed)
        return crossed.last
    }
}
