import ActivityKit
import UIKit

@MainActor let SharedLiveActivities = LiveActivityManager()

/// The rain Live Activity: the radar image and the bar chart on the lock
/// screen for as long as it rains at the user's location.
///
/// The backend drives it, over APNs: the app sends it a push-to-start token
/// and each activity's update token (`POST /v3/mobile/live_activity`), and
/// the backend alone decides when to start, update, alert and end, by the
/// same rules as its rain alerts on every platform.
///
/// The image is the app's only part: an activity cannot download anything,
/// so it shows the last image the app saved (`RadarImageStore`), fetched
/// from the activity's own `radar` URL whenever the app runs.
@MainActor final class LiveActivityManager {
    private let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")
    private var started = false
    private var observed: Set<String> = []
    private var startToken: String?
    private var activityTokens: [String: String] = [:]
    /// The last body the backend accepted, kept across launches: each cold
    /// launch or wake (a push, a location) used to send the same tokens
    /// again. Sent again after `RegistrationRules.refreshInterval` anyway,
    /// and with `force` after every registration.
    private var synced: Data? {
        get {
            guard RegistrationRules.isRecent(defaults?.object(forKey: "liveActivitySyncedAt") as? Date, now: Date()) else { return nil }
            return defaults?.data(forKey: "liveActivitySynced")
        }
        set {
            defaults?.set(newValue, forKey: "liveActivitySynced")
            defaults?.set(newValue == nil ? nil : Date(), forKey: "liveActivitySyncedAt")
        }
    }
    private var attemptedSync: Data?
    private var syncing = false
    private var syncPending = false
    private var forcePending = false
    private var syncRetry: Task<Void, Never>?
    private var syncRetries = 0
    private var refreshing: Task<Void, Never>?
    private var lastRefresh: Date?

    /// How often the app refetches the radar image.
    static let refreshInterval: TimeInterval = 2 * 60

    /// The Live Activity setting, on unless the user turned it off.
    var preferred: Bool { defaults?.object(forKey: "liveActivity") as? Bool ?? true }

    /// Whether activities may appear: the setting, rain alerts, and the
    /// system's per-app Live Activities switch.
    var enabled: Bool {
        preferred && SharedNotificationManager.enabled && ActivityAuthorizationInfo().areActivitiesEnabled
    }

    private var activities: [Activity<RainActivityAttributes>] {
        Activity<RainActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
    }

    /// Starts watching tokens and activities, once per launch.
    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(self, selector: #selector(environmentChanged),
                                               name: MeteocoolEnvironment.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationBecameActive),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
        Task {
            for await token in Activity<RainActivityAttributes>.pushToStartTokenUpdates {
                startToken = Self.hex(token)
                sync()
            }
        }
        Task {
            for await activity in Activity<RainActivityAttributes>.activityUpdates {
                observe(activity, arrivedNow: true)
            }
        }
        Task {
            for await _ in ActivityAuthorizationInfo().activityEnablementUpdates {
                settingChanged()
            }
        }
        Activity<RainActivityAttributes>.activities.forEach { observe($0, arrivedNow: false) }
        dismissEnded()
    }

    /// Follows one activity's token and end. An activity the backend started
    /// arrives here too: iOS gives the app a moment in the background for
    /// its token, which is also the moment to save a radar image for it.
    /// `arrivedNow`: it came while the app runs, rather than before launch.
    private func observe(_ activity: Activity<RainActivityAttributes>, arrivedNow: Bool) {
        guard observed.insert(activity.id).inserted else { return }
        let id = activity.id
        remember(activity, arrivedNow: arrivedNow)
        Task {
            for await token in activity.pushTokenUpdates {
                activityTokens[id] = Self.hex(token)
                sync()
            }
        }
        Task {
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                // A swipe sends `activityToken: null`; the backend keeps it
                // away for the rest of the rain.
                activityTokens[id] = nil
                observed.remove(id)
                sync()
                if state == .ended { dismissEnded() }
                break
            }
        }
        refresh(force: true)
    }

    /// Adds the activity's alert to the past alerts, unless the widget
    /// extension did as it drew the activity (`LiveActivityAlert`).
    private func remember(_ activity: Activity<RainActivityAttributes>, arrivedNow: Bool) {
        let state = activity.content.state, id = activity.id
        // Seen only at launch: about when the forecast it shows was made.
        let received = arrivedNow ? Date() : min(Date(), state.now)
        Task.detached {
            guard LiveActivityAlert.record(state, activityID: id, received: received) else { return }
            await MainActor.run { NotificationCenter.default.post(name: AlertHistory.didChange, object: nil) }
        }
    }

    /// Called when the setting, rain alerts or the system switch change.
    func settingChanged() {
        if !enabled { endAll(immediately: true) }
        sync()
        refresh(force: true)
    }

    @objc private func environmentChanged() {
        // The activities show the old deployment's rain, and that deployment
        // forgets their tokens with the push registration.
        endAll(immediately: true)
        activityTokens.removeAll()
        synced = nil
        sync()
    }

    @objc private func applicationBecameActive() {
        dismissEnded()
        syncRetries = 0
        sync()
    }

    // MARK: - Backend

    /// Sends the tokens to the backend when they changed since the last
    /// successful send. Needs the device's APNs token, which names the
    /// registration; sent again when a registration finishes, because the
    /// backend answers 404 for a device it does not know yet.
    ///
    /// `force` sends them anyway: after a registration, which may be a new
    /// record on the backend (after an unregister, say) that has none of them.
    /// Skipping that send left the backend without a start token, so it fell
    /// back to plain notifications until the app was relaunched.
    func sync(force: Bool = false) {
        syncRetry?.cancel()
        syncRetry = nil
        guard SharedNotificationManager.enabled, let device = SharedNotificationManager.getToken() else { return }
        if force { syncRetries = 0 }
        if syncing {
            syncPending = true
            forcePending = forcePending || force
            return
        }
        let on = enabled
        let body: [String: Any] = [
            "token": device,
            "enabled": on,
            "startToken": on ? startToken ?? NSNull() : NSNull(),
            "activityToken": activities.compactMap { activityTokens[$0.id] }.first ?? NSNull(),
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys), force || json != synced,
              let request = NetworkHelper.createJSONPostRequest(
                dst: NetworkHelper.apiURL.appendingPathComponent("v3/mobile/live_activity").absoluteString, dictionary: body) else { return }
        if json != attemptedSync { syncRetries = 0 }
        attemptedSync = json
        syncing = true
        Task {
            defer {
                syncing = false
                if syncPending {
                    let force = forcePending
                    syncPending = false
                    forcePending = false
                    sync(force: force)
                }
            }
            let result = try? await URLSession.meteocool.data(for: request)
            let status = (result?.1 as? HTTPURLResponse)?.statusCode
            guard let status, (200..<300).contains(status) else {
                // A previous success may belong to a registration that was recreated.
                synced = nil
                // Tokens are not secret, but they are not logged either.
                NSLog("Live Activity tokens not accepted")
                if status == nil || status == 408 || status == 429 || (status ?? 0) >= 500 {
                    retrySync()
                }
                return
            }
            synced = json
            syncRetries = 0
        }
    }

    private func retrySync() {
        guard SharedNotificationManager.enabled, syncRetries < 3 else { return }
        let delay = 1 << syncRetries
        syncRetries += 1
        syncRetry = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            syncRetry = nil
            sync()
        }
    }

    // MARK: - Radar image

    /// Saves a new radar image for the running activity and redraws it.
    /// Runs at most every `refreshInterval` unless `force`d.
    @discardableResult
    func refresh(force: Bool = false) -> Task<Void, Never>? {
        guard enabled, refreshing == nil else { return refreshing }
        guard let activity = activities.first,
              let url = activity.content.state.radar.flatMap(URL.init(string:)) else { return nil }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.refreshInterval { return nil }
        lastRefresh = Date()
        let id = activity.id
        var background = UIBackgroundTaskIdentifier.invalid
        // Ended when time runs out too: a task left running gets the app killed.
        background = UIApplication.shared.beginBackgroundTask(withName: "Live Activity") {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        let task = Task {
            if let saved = await Self.saveImage(from: url),
               let current = activities.first(where: { $0.id == id }) {
                var state = current.content.state
                state.radarSaved = Int(saved.timeIntervalSince1970)
                await Self.update(id, content: ActivityContent(state: state, staleDate: current.content.staleDate))
            }
            refreshing = nil
            if background != .invalid {
                UIApplication.shared.endBackgroundTask(background)
                background = .invalid
            }
        }
        refreshing = task
        return task
    }

    /// Downloads and saves the radar image, unless the saved one is recent.
    private static func saveImage(from url: URL) async -> Date? {
        if let saved = RadarImageStore.load()?.saved, Date().timeIntervalSince(saved) < refreshInterval { return nil }
        guard url.scheme == "https" || NetworkHelper.simulatorTestAPI != nil else { return nil }
        var request = URLRequest(url: url)
        // A cold render takes up to 20 s; a background run has about 30.
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.meteocool.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return RadarImageStore.save(data)
    }

    func endAll(immediately: Bool) {
        for activity in activities {
            let id = activity.id
            Task { await Self.end(id, content: nil, dismissalPolicy: immediately ? .immediate : .default) }
        }
        dismissEnded()
    }

    /// Takes every ended activity off the lock screen at once.
    ///
    /// iOS ends an activity itself after eight hours of rain and leaves it on
    /// the lock screen for up to four more, saying the rain of a forecast long
    /// gone. Its token is dead by then, so the backend cannot reach it, and a
    /// switch of deployment no longer knows it. The backend's own end
    /// dismisses at once; this does the same for every other end.
    private func dismissEnded() {
        for activity in Activity<RainActivityAttributes>.activities where activity.activityState == .ended {
            let id = activity.id
            Task { await Self.end(id, content: nil, dismissalPolicy: .immediate) }
        }
    }

    // `Activity` is not Sendable, so it is looked up again off the main
    // actor rather than handed to ActivityKit's nonisolated methods.

    private nonisolated static func update(_ id: String, content: ActivityContent<RainForecast>) async {
        await Activity<RainActivityAttributes>.activities.first { $0.id == id }?.update(content)
    }

    private nonisolated static func end(_ id: String, content: ActivityContent<RainForecast>?, dismissalPolicy: ActivityUIDismissalPolicy) async {
        await Activity<RainActivityAttributes>.activities.first { $0.id == id }?.end(content, dismissalPolicy: dismissalPolicy)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
