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

    /// Whether a fix is posted after `last`, the last one posted. In the
    /// foreground: a surer fix, or 500 m moved over at least a minute, as
    /// before. In the background (significant changes; CarPlay, about once a
    /// second, often with the phone locked): every fix, except one that only
    /// repeats the last, which used to post, measure the air pressure and
    /// redraw the settings once a second while the car stood still.
    static func shouldPost(_ fix: CLLocation, after last: CLLocation?, background: Bool) -> Bool {
        guard let last else { return true }
        // An unknown altitude (-1) is no gain.
        let surer = fix.horizontalAccuracy < last.horizontalAccuracy
            || (fix.verticalAccuracy >= 0 && fix.verticalAccuracy + 1 < last.verticalAccuracy)
        if background { return surer || !repeats(fix, last) }
        return surer || (fix.distance(from: last) > 500 && fix.timestamp.timeIntervalSince(last.timestamp) >= 60)
    }

    /// The same place, within the fix's own uncertainty, at the same speed:
    /// nothing the backend would learn (its travel mode reads the speed).
    static func repeats(_ fix: CLLocation, _ last: CLLocation) -> Bool {
        let speed = fix.speed >= 0 && last.speed >= 0 ? abs(fix.speed - last.speed) < 1 : (fix.speed < 0) == (last.speed < 0)
        return fix.distance(from: last) <= fix.horizontalAccuracy && speed
    }
}
