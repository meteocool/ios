import CoreLocation
import Foundation

/// When the app posts its push registration (`post_location`) and the Live
/// Activity tokens, rather than doing it on every wake.
enum RegistrationRules {
    /// A cold launch or background wake used to post the registration and
    /// the tokens again, and wake the GPS for a fix to post with. One made
    /// with the same token, API and settings this recently is what the
    /// backend still holds: a moved phone posts through its location updates,
    /// and the backend's `location_check` push asks after a quiet day anyway.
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

    /// Movement CarPlay's accurate updates report: enough for the car's
    /// map, without a fix every second.
    static let distanceFilter: CLLocationDistance = 50

    /// A fix this accurate is enough for the alerts and the map: the updates
    /// drop to `kCLLocationAccuracyKilometer` after it (they asked for 100 m).
    static let goodEnoughAccuracy: CLLocationAccuracy = 100

    /// Whether a fix is worth posting after `last`. A significant-change fix
    /// is the movement itself; other fixes, about one a second from CarPlay
    /// or the location button, post when they moved 500 m over at least a
    /// minute, or halved the uncertainty.
    static func shouldPost(_ fix: CLLocation, after last: CLLocation?, significantChange: Bool) -> Bool {
        guard let last, !significantChange else { return true }
        if fix.horizontalAccuracy >= 0, fix.horizontalAccuracy < last.horizontalAccuracy / 2 { return true }
        // Altitude newly known, or much surer; an unknown one (-1) is no gain.
        if fix.verticalAccuracy >= 0, last.verticalAccuracy < 0 || fix.verticalAccuracy < last.verticalAccuracy / 2 { return true }
        return fix.distance(from: last) > 500 && fix.timestamp.timeIntervalSince(last.timestamp) >= 60
    }
}
