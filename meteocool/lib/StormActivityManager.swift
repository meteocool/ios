import ActivityKit
import UIKit

/// The storm Live Activity: the storm heading for the phone, on the lock
/// screen from when it is foreseen until it has passed.
///
/// As with the rain's (`LiveActivityManager`, which owns this and passes its
/// events on), the backend alone starts, updates and ends it, over APNs. The
/// app sends it this type's tokens (`POST v3/mobile/storm_activity`), only
/// while the user has the mode on (`StormApproachRules.isOn`), and keeps it
/// to one activity.
@MainActor final class StormActivityManager {
    private let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")
    /// Whether activities may appear at all: `LiveActivityManager.enabled`.
    private let allowed: () -> Bool
    private var observed: Set<String> = []
    private var activityTokens: [String: String] = [:]
    /// Ended by the app because a newer one came, until iOS has ended them.
    private var superseded: Set<String> = []
    /// Not private: the check has no APNs to hand it one.
    var startToken: String?
    private var watchesStartToken = false
    private lazy var tokens = ActivityTokenSync(
        path: "v3/mobile/storm_activity", syncedKey: "stormActivitySynced",
        body: { [weak self] in self?.body(device: $0) },
        settled: { [weak self] enabled in
            guard let self, !enabled, !isOn else { return }
            offered = false
        })

    init(allowed: @escaping () -> Bool) { self.allowed = allowed }

    private var isOn: Bool {
        StormApproachRules.isOn(defaults, experimental: MeteocoolEnvironment.current.hasExperimentalFeatures)
    }

    /// The mode, and what every Live Activity needs.
    var enabled: Bool { isOn && allowed() }

    /// The backend may hold this phone's tokens, so it is told once when the
    /// mode goes off. A phone that never had it on sends nothing.
    private var offered: Bool {
        get { defaults?.bool(forKey: "stormActivityOffered") == true }
        set { defaults?.set(newValue, forKey: "stormActivityOffered") }
    }

    private var running: [Activity<StormActivityAttributes>] {
        Activity<StormActivityAttributes>.activities.filter {
            ($0.activityState == .active || $0.activityState == .stale) && !superseded.contains($0.id)
        }
    }

    /// Watches activities, once per launch, whether or not the mode is on: one
    /// may be left of when it was, or on its way, and is ended.
    func start() {
        watchStartToken()
        Task {
            for await activity in Activity<StormActivityAttributes>.activityUpdates {
                observe(activity, arrivedNow: true)
            }
        }
        running.forEach { observe($0, arrivedNow: false) }
        dismissEnded(all: false)
    }

    /// Asks iOS for the token to start one by, from when the mode is first on.
    private func watchStartToken() {
        guard isOn, !watchesStartToken else { return }
        watchesStartToken = true
        Task {
            for await token in Activity<StormActivityAttributes>.pushToStartTokenUpdates {
                startToken = Self.hex(token)
                sync()
            }
        }
    }

    private func observe(_ activity: Activity<StormActivityAttributes>, arrivedNow: Bool) {
        guard observed.insert(activity.id).inserted else { return }
        let id = activity.id
        Task {
            for await token in activity.pushTokenUpdates {
                activityTokens[id] = Self.hex(token)
                sync()
            }
        }
        Task {
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                // A swipe sends `activityToken: null`, and the backend keeps
                // it away for the rest of this approach.
                activityTokens[id] = nil
                observed.remove(id)
                superseded.remove(id)
                sync()
                if state == .ended {
                    // In case the state comes before the content it ended
                    // with, which says whether it may stay.
                    try? await Task.sleep(for: .seconds(2))
                    dismissEnded(all: false)
                }
                break
            }
        }
        // One that was on its way when the mode went off.
        guard enabled else { return endAll() }
        remember(activity, arrivedNow: arrivedNow)
        let states = running.map { (id: $0.id, observed: $0.content.state.observed) }
        for id in StormApproachRules.superseded(states, arrived: arrivedNow ? id : nil) {
            superseded.insert(id)
            Task { await Self.end(id) }
        }
    }

    /// Adds the activity's alert to the past alerts, as the rain's is.
    private func remember(_ activity: Activity<StormActivityAttributes>, arrivedNow: Bool) {
        let state = activity.content.state, id = activity.id
        let received = arrivedNow ? Date() : min(Date(), Date(timeIntervalSince1970: TimeInterval(state.observed)))
        Task.detached {
            guard LiveActivityAlert.record(state, activityID: id, received: received) else { return }
            await MainActor.run { NotificationCenter.default.post(name: AlertHistory.didChange, object: nil) }
        }
    }

    /// Called when the mode, the Live Activity setting, the alerts or the
    /// system switch change.
    func settingChanged() {
        watchStartToken()
        if !enabled { endAll() }
        sync()
    }

    /// The deployment before knew the storm, and forgets the tokens with the
    /// push registration. The new one never had them.
    func environmentChanged() {
        watchStartToken()
        endAll()
        activityTokens.removeAll()
        offered = false
        tokens.forget()
        sync()
    }

    /// The app was opened, on an ended storm perhaps: it has been read.
    func applicationBecameActive() {
        dismissEnded(all: true)
        // The push that ends one is lost on a phone that was offline for long.
        // Told again that it runs, the backend ends one whose storm is over.
        // Ending it here would read as a swipe, and lose a storm still coming.
        tokens.resume(force: !running.isEmpty)
    }

    // MARK: - Backend

    func sync(force: Bool = false) { tokens.sync(force: force) }

    private func body(device: String) -> [String: Any]? {
        guard isOn else {
            return offered ? Self.body(device: device, on: false, startToken: nil, activityToken: nil) : nil
        }
        offered = true
        guard enabled else { return Self.body(device: device, on: false, startToken: nil, activityToken: nil) }
        let current = running.first
        let token = current.flatMap { activityTokens[$0.id] ?? $0.pushToken.map(Self.hex) }
        // One runs whose token has not come yet. `null` would say it was
        // swiped away; the token's arrival syncs.
        if current != nil, token == nil { return nil }
        let start = startToken ?? Activity<StormActivityAttributes>.pushToStartToken.map(Self.hex)
        guard ActivityTokenSync.maySend(enabled: true, startToken: start) else { return nil }
        return Self.body(device: device, on: true, startToken: start, activityToken: token)
    }

    private static func body(device: String, on: Bool, startToken: String?, activityToken: String?) -> [String: Any] {
        ["token": device, "enabled": on, "startToken": startToken ?? NSNull(), "activityToken": activityToken ?? NSNull()]
    }

    // MARK: - Ending

    private func endAll() {
        for activity in Activity<StormActivityAttributes>.activities where activity.activityState != .dismissed {
            let id = activity.id
            Task { await Self.end(id) }
        }
    }

    /// Takes ended activities off the lock screen. The backend leaves one for
    /// five minutes to say how the storm ended, which stands unless `all`. One
    /// that iOS ended still tells of a storm on its way, and never stays.
    private func dismissEnded(all: Bool) {
        for activity in Activity<StormActivityAttributes>.activities where activity.activityState == .ended {
            guard all || StormApproachRules.phase(activity.content.state) != .ended else { continue }
            let id = activity.id
            Task { await Self.end(id) }
        }
    }

    // Looked up again off the main actor, as in `LiveActivityManager`.
    private nonisolated static func end(_ id: String) async {
        await Activity<StormActivityAttributes>.activities.first { $0.id == id }?.end(nil, dismissalPolicy: .immediate)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
