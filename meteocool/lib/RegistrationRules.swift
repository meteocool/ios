import CoreLocation
import Foundation

/// When the app posts its push registration (`post_location`) and the Live
/// Activity tokens, rather than doing it on every wake.
enum RegistrationRules {
    struct Removal {
        let keepsWidgets: Bool
        let request: URLRequest

        init(token: String, api: URL, registered: URL?, enabled: Bool, authorized: Bool?) {
            let origin = registered ?? api
            // Core Location can report denial before the first notification permission read.
            keepsWidgets = enabled && authorized != false && origin == api
            var request = URLRequest(url: origin.appendingPathComponent(keepsWidgets ? "v3/mobile/location" : "unregister"))
            request.httpMethod = keepsWidgets ? "DELETE" : "POST"
            request.timeoutInterval = 20
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(["token": token])
            self.request = request
        }

        func acceptsAbsent(status: Int, data: Data) -> Bool {
            if keepsWidgets { return status == 404 }
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            return status == 200 && body?["message"] as? String == "not registered"
        }
    }

    /// How long a background launch or wake leaves a registration alone: one
    /// made with the same token, API and settings this recently is what the
    /// backend still holds, so it is not posted again, nor the GPS woken for
    /// a fix to post with. A moved phone posts through its location updates,
    /// opening the app posts, and the backend's `location_check` push asks
    /// after a quiet day.
    static let refreshInterval: TimeInterval = 6 * 3600

    /// The app group keys of the last registration the backend accepted.
    static let fingerprintKey = "registrationFingerprint"
    static let atKey = "registrationAt"

    /// What a registration says besides where the phone is, and where it is posted.
    static func fingerprint(_ settings: [String: Any], origin: URL) -> String? {
        var settings = settings
        settings["origin"] = origin.absoluteString
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: .sortedKeys) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether `at` is recent enough to leave alone; never a time ahead of now.
    static func isRecent(_ at: Date?, now: Date) -> Bool {
        guard let at else { return false }
        let age = now.timeIntervalSince(at)
        return age >= 0 && age < refreshInterval
    }

    /// Whether the registration stored is the one that would be posted now.
    static func isCurrent(_ fingerprint: String?, stored: String?, at: Date?, now: Date) -> Bool {
        guard let fingerprint, fingerprint == stored else { return false }
        return isRecent(at, now: now)
    }

    /// Whether a fix is posted after `last`, the last one posted. In the
    /// foreground: a surer fix, or 500 m moved over at least a minute. In
    /// the background (significant changes; CarPlay, about once a second,
    /// often with the phone locked): every fix but a repeat of the last, so
    /// a car standing still does not post and measure the air pressure
    /// every second.
    static func shouldPost(_ fix: CLLocation, after last: CLLocation?, background: Bool) -> Bool {
        guard let last else { return true }
        // An unknown altitude (-1) is no gain.
        let surer = fix.horizontalAccuracy < last.horizontalAccuracy
            || (fix.verticalAccuracy >= 0 && fix.verticalAccuracy + 1 < last.verticalAccuracy)
        if background { return surer || !repeats(fix, last) }
        return surer || (fix.distance(from: last) > 500 && fix.timestamp.timeIntervalSince(last.timestamp) >= 60)
    }

    /// Standing where the last one stood, within the fix's own uncertainty
    /// and 50 m, at the same speed: nothing the backend would learn (its
    /// travel mode reads the speed). A moving or unknown-speed fix is never a repeat.
    static func repeats(_ fix: CLLocation, _ last: CLLocation) -> Bool {
        guard fix.speed >= 0, fix.speed < 1, last.speed >= 0, abs(fix.speed - last.speed) < 1 else { return false }
        return fix.distance(from: last) <= min(fix.horizontalAccuracy, 50)
    }
}
