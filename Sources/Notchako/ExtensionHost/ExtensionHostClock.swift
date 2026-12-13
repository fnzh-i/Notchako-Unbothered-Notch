import Foundation

/// Seconds on a monotonic clock for activity lifetimes and level freshness.
/// Like the uptime clock it replaced, it stops while the Mac sleeps, so
/// nothing runs out during sleep. It reads no boot time: values only count
/// from the first time it is asked.
enum ExtensionHostClock {
    private static let origin = SuspendingClock.now

    static func now() -> TimeInterval {
        let elapsed = origin.duration(to: SuspendingClock.now).components
        return TimeInterval(elapsed.seconds) + TimeInterval(elapsed.attoseconds) / 1e18
    }
}
