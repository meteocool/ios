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
        let previousAPI = URL(string: "https://api-next.meteocool.com/")!
        for permission in [nil, true, false] as [Bool?] {
            for origin in [nil, api, previousAPI] as [URL?] {
                for enabled in [true, false] {
                    let removal = RegistrationRules.Removal(token: "aa", api: api, registered: origin,
                                                            enabled: enabled, authorized: permission)
                    let request = removal.request
                    check(request.url?.host == (origin ?? api).host, "remove from the registered deployment")
                    let body = try? JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
                    check(body == ["token": "aa"], "removal addresses only the APNs device token")
                    if permission != false && enabled && origin != previousAPI {
                        check(request.httpMethod == "DELETE" && request.url?.path == "/v3/mobile/location",
                              "losing location, including at startup, must preserve fixed widgets")
                        check(removal.keepsWidgets && removal.acceptsAbsent(status: 404, data: Data()),
                              "a missing phone location must preserve the widget receipt")
                    } else {
                        check(request.httpMethod == "POST" && request.url?.path == "/unregister" && !removal.keepsWidgets,
                              "deployment switch or disabled alerts must remove the whole registration")
                        check(!removal.acceptsAbsent(status: 404, data: Data()), "an unknown legacy route is not success")
                        check(removal.acceptsAbsent(status: 200, data: Data(#"{"message":"not registered"}"#.utf8)),
                              "legacy already removed response")
                    }
                }
            }
        }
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

        func fix(_ latitude: Double, accuracy: Double = 10, vertical: Double = 10, speed: Double = 0, seconds: Double = 0) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 11.575), altitude: 500,
                       horizontalAccuracy: accuracy, verticalAccuracy: vertical, course: 0, speed: speed,
                       timestamp: now.addingTimeInterval(seconds))
        }
        let last = fix(48.1)
        check(RegistrationRules.shouldPost(last, after: nil, background: false), "the first fix posts")
        check(RegistrationRules.shouldPost(last, after: nil, background: true), "the first background fix posts")
        // CarPlay while driving: a fix a second, each 14 m on, every one posts.
        var posts = 0
        var previous = last
        for second in 1 ... 60 {
            let next = fix(48.1 + Double(second) * 0.000125, speed: 14, seconds: Double(second))
            if RegistrationRules.shouldPost(next, after: previous, background: true) {
                posts += 1
                previous = next
            }
        }
        check(posts == 60, "every moving CarPlay fix posts (\(posts))")
        // Standing still: the same place within its uncertainty, same speed, is a repeat.
        posts = 0
        previous = fix(48.1, speed: 0)
        for second in 1 ... 60 {
            let next = fix(48.1 + (second.isMultiple(of: 2) ? 0.00003 : -0.00003), vertical: second.isMultiple(of: 3) ? -1 : 10,
                           speed: 0, seconds: Double(second))
            if RegistrationRules.shouldPost(next, after: previous, background: true) {
                posts += 1
                previous = next
            }
        }
        check(posts == 0, "a still car's repeats post nothing (\(posts))")
        check(RegistrationRules.shouldPost(fix(48.1, speed: 0, seconds: 1), after: fix(48.1, speed: 14), background: true),
              "stopping posts: the backend's travel mode reads the speed")
        check(RegistrationRules.shouldPost(fix(48.1, accuracy: 5, seconds: 1), after: last, background: true), "a surer fix posts")
        check(RegistrationRules.shouldPost(fix(48.1, vertical: 5, seconds: 1), after: last, background: false), "a surer altitude posts")
        check(!RegistrationRules.shouldPost(fix(48.1, vertical: -1, seconds: 1), after: last, background: false),
              "an unknown altitude is no gain")
        check(RegistrationRules.shouldPost(fix(48.11, seconds: 60), after: last, background: false), "1.1 km on after a minute posts")
        check(!RegistrationRules.shouldPost(fix(48.11, seconds: 30), after: last, background: false),
              "in the foreground, not within the minute")
        check(RegistrationRules.shouldPost(fix(48.1001, accuracy: 65, speed: 12, seconds: 1), after: fix(48.1, accuracy: 65, speed: 12),
                                           background: true), "a moving car posts though its fix is unsure")
        check(RegistrationRules.shouldPost(fix(48.112, accuracy: 1414, speed: -1, seconds: 300), after: fix(48.1, accuracy: 1414, speed: -1),
                                           background: true), "a significant change 1.3 km on posts, however unsure the cell fix")
        check(RegistrationRules.shouldPost(fix(48.1006, accuracy: 200, speed: 0, seconds: 60), after: fix(48.1, accuracy: 200, speed: 0),
                                           background: true), "a standing fix 67 m on posts, however unsure")
        print("RegistrationRulesCheck: all checks passed")
    }
}
