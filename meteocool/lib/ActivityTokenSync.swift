import Foundation

/// Sends one Live Activity type's tokens to its route, when they changed
/// since the last successful send. Needs the device's APNs token, which names
/// the registration; sent again when a registration finishes, because the
/// backend answers 404 for a device it does not know yet. APNs may not have
/// answered this launch yet: a push that starts an activity launches the app
/// for its token. The stored one then names the registration the backend holds.
@MainActor final class ActivityTokenSync {
    private let path: String
    private let syncedKey: String
    /// What to send for this device token; nil while there is nothing to say.
    private let body: (String) -> [String: Any]?
    /// The backend holds, or has refused for good, a body with this `enabled`.
    private let settled: (Bool) -> Void
    private let defaults = UserDefaults(suiteName: "group.org.frcy.app.meteocool")

    /// `syncedKey`: where the last accepted body is kept, its time beside it.
    init(path: String, syncedKey: String, body: @escaping (String) -> [String: Any]?, settled: @escaping (Bool) -> Void = { _ in }) {
        self.path = path
        self.syncedKey = syncedKey
        self.body = body
        self.settled = settled
    }

    /// The last body the backend accepted, kept across launches: each cold
    /// launch or wake (a push, a location) used to send the same tokens
    /// again. Sent again after `RegistrationRules.refreshInterval` anyway,
    /// and with `force` after every registration.
    private var synced: Data? {
        get {
            guard RegistrationRules.isRecent(defaults?.object(forKey: syncedKey + "At") as? Date, now: Date()) else { return nil }
            return defaults?.data(forKey: syncedKey)
        }
        set {
            defaults?.set(newValue, forKey: syncedKey)
            defaults?.set(newValue == nil ? nil : Date(), forKey: syncedKey + "At")
        }
    }
    private var attempted: Data?
    private var syncing = false
    private var pending = false
    private var forcePending = false
    private var retry: Task<Void, Never>?
    private var retries = 0

    /// `force` sends them anyway: after a registration, which may be a new
    /// record on the backend (after an unregister, say) that has none of them.
    /// Skipping that send left the backend without a start token, so it fell
    /// back to plain notifications until the app was relaunched.
    func sync(force: Bool = false) {
        retry?.cancel()
        retry = nil
        guard SharedNotificationManager.enabled,
              let device = SharedNotificationManager.getToken() ?? defaults?.string(forKey: "pushToken") else { return }
        if force { retries = 0 }
        if syncing {
            pending = true
            forcePending = forcePending || force
            return
        }
        guard let body = body(device) else {
            // Nothing to say yet: what is said next goes to the new record too.
            if force { synced = nil }
            return
        }
        guard let json = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys) else { return }
        let enabled = body["enabled"] as? Bool == true
        guard force || json != synced else { return settled(enabled) }
        guard let request = NetworkHelper.createJSONPostRequest(
            dst: NetworkHelper.apiURL.appendingPathComponent(path).absoluteString, dictionary: body) else { return }
        if json != attempted { retries = 0 }
        attempted = json
        syncing = true
        Task {
            defer {
                syncing = false
                if pending {
                    let force = forcePending
                    pending = false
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
                } else {
                    settled(enabled)
                }
                return
            }
            synced = json
            retries = 0
            settled(enabled)
        }
    }

    private func retrySync() {
        guard SharedNotificationManager.enabled, retries < 3 else { return }
        let delay = 1 << retries
        retries += 1
        retry = Task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            retry = nil
            sync()
        }
    }

    /// The app came to the front: a send that ran out of retries gets new
    /// ones. `force` as for `sync`.
    func resume(force: Bool = false) {
        retries = 0
        sync(force: force)
    }

    /// Whether a body may go out as it is. Early in a launch iOS may not have
    /// given the start token yet, and `null` would wipe the one the backend
    /// holds; its arrival syncs. Once APNs has answered, there is none.
    static func maySend(enabled: Bool, startToken: String?) -> Bool {
        !enabled || startToken != nil || SharedNotificationManager.getToken() != nil
    }

    /// Forgets what was accepted: another deployment holds none of it.
    func forget() { synced = nil }
}
