import CoreLocation
import Foundation

// Checks RegistrationRules: when a wake leaves the registration alone, and
// which fixes are posted. Compiled with meteocool/lib/RegistrationRules.swift alone.

@inline(__always) func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if !condition {
        FileHandle.standardError.write("RegistrationRulesCheck line \(line): \(message)\n".data(using: .utf8)!)
        exit(1)
    }
}

@main
enum RegistrationRulesCheck {
    static func main() {
        let api = URL(string: "https://app.meteocool.com/")!
        let settings: [String: Any] = ["token": "aa", "ahead": 15, "intensity": 20, "pausedUntil": NSNull(), "lang": "de"]
        let stored = RegistrationRules.fingerprint(settings, origin: api)
        let now = Date()
        let hourAgo = now.addingTimeInterval(-3600)
        check(stored != nil, "settings with a null mute make a fingerprint")
        check(RegistrationRules.fingerprint(settings, origin: api) == stored, "the same settings make the same fingerprint")
        check(RegistrationRules.isCurrent(stored, stored: stored, at: hourAgo, now: now), "a wake an hour later posts nothing")

        var muted = settings
        muted["pausedUntil"] = 1_800_000_000
        check(!RegistrationRules.isCurrent(RegistrationRules.fingerprint(muted, origin: api), stored: stored, at: hourAgo, now: now),
              "a changed setting posts")
        var token = settings
        token["token"] = "bb"
        check(!RegistrationRules.isCurrent(RegistrationRules.fingerprint(token, origin: api), stored: stored, at: hourAgo, now: now),
              "a new APNs token posts")
        check(!RegistrationRules.isCurrent(RegistrationRules.fingerprint(settings, origin: URL(string: "https://dev.meteocool.com/")!),
                                           stored: stored, at: hourAgo, now: now), "another deployment posts")
        check(!RegistrationRules.isCurrent(stored, stored: stored, at: now.addingTimeInterval(-RegistrationRules.refreshInterval), now: now),
              "a registration as old as the interval is posted again")
        check(RegistrationRules.refreshInterval < 24 * 3600, "posted again before the backend's quiet day (LOCATION_QUIET)")
        check(!RegistrationRules.isCurrent(stored, stored: nil, at: hourAgo, now: now), "nothing recorded posts")
        check(!RegistrationRules.isCurrent(stored, stored: stored, at: nil, now: now), "no time recorded posts")
        check(!RegistrationRules.isCurrent(stored, stored: stored, at: now.addingTimeInterval(60), now: now), "a clock set back posts")

        func fix(_ latitude: Double, accuracy: Double = 10, vertical: Double = 10, seconds: Double = 0) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 11.575), altitude: 500,
                       horizontalAccuracy: accuracy, verticalAccuracy: vertical, course: 0, speed: 30,
                       timestamp: now.addingTimeInterval(seconds))
        }
        let last = fix(48.1)
        check(RegistrationRules.shouldPost(last, after: nil, significantChange: false), "the first fix posts")
        check(RegistrationRules.shouldPost(fix(48.1, seconds: 1), after: last, significantChange: true), "a significant change posts")
        // CarPlay with the phone locked: a fix a second, a few metres on, the accuracy wobbling.
        var posts = 0
        var previous = last
        for second in 1 ... 59 {
            let next = fix(48.1 + Double(second) * 0.0003, accuracy: second.isMultiple(of: 2) ? 9.5 : 10,
                           vertical: second.isMultiple(of: 3) ? -1 : 9, seconds: Double(second))
            if RegistrationRules.shouldPost(next, after: previous, significantChange: false) {
                posts += 1
                previous = next
            }
        }
        check(posts == 0, "a minute of CarPlay fixes posts nothing new, not one a second (\(posts))")
        check(RegistrationRules.shouldPost(fix(48.11, seconds: 60), after: last, significantChange: false), "1.1 km on after a minute posts")
        check(!RegistrationRules.shouldPost(fix(48.11, seconds: 30), after: last, significantChange: false), "but not within the minute")
        check(RegistrationRules.shouldPost(fix(48.1, accuracy: 30, seconds: 5), after: fix(48.1, accuracy: 1000), significantChange: false),
              "a cell fix sharpened to Wi-Fi posts")
        check(RegistrationRules.shouldPost(fix(48.1, seconds: 5), after: fix(48.1, vertical: -1), significantChange: false),
              "an altitude newly known posts")
        print("RegistrationRulesCheck: all checks passed")
    }
}
