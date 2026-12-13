import Foundation
import NotchakoExtensionKit

/// What one extension may ask the notch to show. Compiled into the host; a
/// companion can never widen it.
struct ExtensionActivityPolicy: Equatable, Sendable {
    var allowedKinds: Set<ExtensionActivityKind>
    var maximumPriority: ExtensionActivityPriority
    /// Longest time between renewals. `nil` lets an activity stay until its
    /// owner ends it or disconnects (it may still ask for a shorter time).
    var maximumTimeToLive: TimeInterval?

    /// The mascot: short, user-started sessions that cover anything ambient.
    static let notchWho = ExtensionActivityPolicy(allowedKinds: [.recognition], maximumPriority: .urgent,
                                                  maximumTimeToLive: 60)
    /// The music bars: background decoration only. Browser Live Audio asks for
    /// 30 seconds and renews every 20, so a minute leaves room for a late
    /// renewal while a companion that stops renewing still goes away.
    static let browserLiveAudio = ExtensionActivityPolicy(allowedKinds: [.visualization], maximumPriority: .ambient,
                                                          maximumTimeToLive: 60)
}

/// Why an activity request was turned down.
enum ExtensionActivityRefusal: Error, Equatable, Sendable {
    /// The sender is not an approved extension.
    case unknownOwner
    /// The request did not pass `ExtensionActivityRequest.validate()`.
    case malformed
    /// That extension may not present this kind of activity.
    case kindNotAllowed
    /// The identifier belongs to another extension's activity.
    case identifierTaken
    /// A renewal tried to turn the activity into another kind.
    case kindChanged
    /// The owner already holds as many activities as one extension may.
    case tooMany
}

/// Decides which extension activity the notch presents. Pure logic: no UI, no
/// timers. The caller supplies the clock and calls `removeExpired()` when
/// `nextExpiry` comes due.
///
/// Rules (architecture section 7):
/// - the owner always comes from the authenticated connection, never the message;
/// - identifiers are unique: one owned by another extension is refused;
/// - kind, priority and lifetime are limited by the owner's policy;
/// - the highest priority is presented, the most recent first among equals;
///   lower ones wait and come back when it ends;
/// - activities expire unless renewed, only their owner can end them, and all of
///   an owner's activities go when it disconnects;
/// - one owner holds at most `maximumActivitiesPerOwner` at a time.
@MainActor
final class ExtensionActivityCoordinator {
    /// Each companion needs one or two at most; the cap keeps a misbehaving
    /// one from filling the host with activities.
    static let maximumActivitiesPerOwner = 4

    private let policies: [ExtensionIdentifier: ExtensionActivityPolicy]
    private let clock: () -> TimeInterval
    /// In arrival order, so "most recent" survives equal start times.
    private(set) var activities: [ExtensionActivity] = []
    /// Called after anything held changes (added, renewed, ended, expired, removed).
    var onChange: (() -> Void)?

    init(policies: [ExtensionIdentifier: ExtensionActivityPolicy], clock: @escaping () -> TimeInterval) {
        self.policies = policies
        self.clock = clock
    }

    /// The activity the notch should show now, if any.
    var presented: ExtensionActivity? {
        let now = clock()
        return activities.enumerated()
            .filter { !$0.element.isExpired(at: now) }
            .max { a, b in
                if a.element.priority != b.element.priority { return a.element.priority < b.element.priority }
                if a.element.startedAt != b.element.startedAt { return a.element.startedAt < b.element.startedAt }
                return a.offset < b.offset
            }?.element
    }

    /// Earliest time an activity runs out, for the caller's single timer.
    var nextExpiry: TimeInterval? { activities.compactMap(\.expiresAt).min() }

    func activity(_ id: UUID) -> ExtensionActivity? { activities.first { $0.id == id } }

    /// True while `owner` holds the unexpired activity `id`.
    func holds(_ id: UUID, ownedBy owner: ExtensionIdentifier) -> Bool {
        guard let activity = activity(id) else { return false }
        return activity.owner == owner && !activity.isExpired(at: clock())
    }

    /// Starts or renews an activity for `owner`.
    @discardableResult
    func begin(_ request: ExtensionActivityRequest,
               from owner: ExtensionIdentifier) -> Result<ExtensionActivity, ExtensionActivityRefusal> {
        let expired = pruneExpired()
        defer { if expired { onChange?() } }
        guard let policy = policies[owner] else { return .failure(.unknownOwner) }
        guard (try? request.validate()) != nil else { return .failure(.malformed) }
        guard policy.allowedKinds.contains(request.kind) else { return .failure(.kindNotAllowed) }

        let now = clock()
        let priority = min(request.priority, policy.maximumPriority)
        let lifetime: TimeInterval? = switch (request.timeToLive, policy.maximumTimeToLive) {
        case (let asked?, let cap?): min(asked, cap)
        case (let asked?, nil): asked
        case (nil, let cap?): cap
        case (nil, nil): nil
        }
        let expiresAt = lifetime.map { now + $0 }

        if let index = activities.firstIndex(where: { $0.id == request.id }) {
            let existing = activities[index]
            guard existing.owner == owner else { return .failure(.identifierTaken) }
            guard existing.kind == request.kind else { return .failure(.kindChanged) }
            // A renewal keeps its place in line; only the expiry and priority move.
            let renewed = ExtensionActivity(id: existing.id, owner: owner, kind: existing.kind, priority: priority,
                                            startedAt: existing.startedAt, expiresAt: expiresAt)
            if renewed != existing {
                activities[index] = renewed
                if !expired { onChange?() }
            }
            return .success(renewed)
        }

        guard activities.count(where: { $0.owner == owner }) < Self.maximumActivitiesPerOwner else {
            return .failure(.tooMany)
        }
        let activity = ExtensionActivity(id: request.id, owner: owner, kind: request.kind, priority: priority,
                                         startedAt: now, expiresAt: expiresAt)
        activities.append(activity)
        if !expired { onChange?() }
        return .success(activity)
    }

    /// Ends one activity. Only its owner may do that.
    @discardableResult
    func end(_ id: UUID, from owner: ExtensionIdentifier) -> Bool {
        guard let index = activities.firstIndex(where: { $0.id == id }), activities[index].owner == owner else {
            return false
        }
        activities.remove(at: index)
        onChange?()
        return true
    }

    /// Everything an owner had, for a disconnect or the extension being turned off.
    func removeAll(ownedBy owner: ExtensionIdentifier) {
        let before = activities.count
        activities.removeAll { $0.owner == owner }
        if activities.count != before { onChange?() }
    }

    /// Drops activities whose time ran out.
    func removeExpired() {
        if pruneExpired() { onChange?() }
    }

    private func pruneExpired() -> Bool {
        let now = clock()
        let before = activities.count
        activities.removeAll { $0.isExpired(at: now) }
        return activities.count != before
    }
}
