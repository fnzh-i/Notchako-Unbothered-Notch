import Foundation
import IOKit.ps

struct BatteryInfo: Equatable {
    var percent: Int
    var isCharging: Bool
    var isPluggedIn: Bool
}

/// Push-based battery updates: macOS calls us only when something changes.
/// No polling timer = ~0% CPU while idle.
final class BatteryMonitor {
    var onChange: ((BatteryInfo, _ plugChanged: Bool) -> Void)?
    private var source: CFRunLoopSource?
    private var last: BatteryInfo?

    func start() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<BatteryMonitor>.fromOpaque(ctx).takeUnretainedValue().refresh()
        }, ctx)?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        refresh()
    }

    private func refresh() {
        guard let info = Self.read(), info != last else { return }
        let plugChanged = last != nil && last?.isPluggedIn != info.isPluggedIn
        last = info
        onChange?(info, plugChanged)
    }

    static func read() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
            else { continue }
            let cap = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = max(d[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            return BatteryInfo(
                percent: Int((Double(cap) / Double(max) * 100).rounded()),
                isCharging: d[kIOPSIsChargingKey] as? Bool ?? false,
                isPluggedIn: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            )
        }
        return nil
    }
}
